//+------------------------------------------------------------------+
//| RiskManager.mqh                                                   |
//| QuantCore EA - pre-trade risk, sizing, drawdown, kill switch      |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//|                                                                   |
//| Persistence (terminal Global Variables, prefix QC_<magic>_<sym>_):|
//|   PEAK / PEAKT  equity peak and its time                          |
//|   KILL          latched kill switch (non-zero = active)           |
//|   EMERGENCY     manual emergency flag (non-zero = active)         |
//| Manual reset after a drawdown kill: delete KILL and PEAK in       |
//| Tools > Global Variables (otherwise the old peak re-triggers).    |
//| After deposits/withdrawals also delete PEAK.                      |
//+------------------------------------------------------------------+
#ifndef QC_RISKMANAGER_MQH
#define QC_RISKMANAGER_MQH

#include "Types.mqh"
#include "Utils.mqh"
#include "Logger.mqh"

const int    QC_ES_WINDOW_MAX      = 200;    // rolling window of closed trades
const double QC_RISK_TOLERANCE     = 1.02;   // allowed overshoot from price drift between sizing and send
const double QC_SOFT_RISK_FACTOR   = 0.5;    // risk multiplier when a soft limit is active
const double QC_ES_HARD_MULT       = 2.0;    // ES above this multiple of the limit blocks entries
const double QC_KELLY_MAX_F        = 0.99;   // keep 1 - f > 0 for a full -1R loss
const string QC_GV_PEAK            = "PEAK";
const string QC_GV_PEAK_TIME       = "PEAKT";
const string QC_GV_KILL            = "KILL";
const string QC_GV_EMERGENCY       = "EMERGENCY";

//+------------------------------------------------------------------+
//| CRiskManager                                                      |
//+------------------------------------------------------------------+
class CRiskManager
{
private:
   SRiskConfig   m_cfg;
   bool          m_inited;
   bool          m_tester;
   string        m_gv;                 // global variable prefix
   SRiskSnapshot m_snap;
   ENUM_HEALTH   m_health;

   double        m_peak_equity;
   datetime      m_peak_time;
   bool          m_kill;

   datetime      m_day_start;
   double        m_day_start_balance;
   double        m_daily_realized;
   bool          m_daily_halt;

   int           m_consec_losses;
   datetime      m_cooldown_until;

   double        m_pnl_window[];       // closed trade P&L, % of balance before the trade
   int           m_pnl_count;
   int           m_pnl_head;
   double        m_es_pct;

   //+---------------------------------------------------------------+
   //| Server-day start for a time. Params: t. Return: midnight.      |
   //+---------------------------------------------------------------+
   datetime DayStart(const datetime t)
   {
      return (datetime)((long)t - ((long)t % QC_SECONDS_PER_DAY));
   }

   //+---------------------------------------------------------------+
   //| Realized P&L of this EA's deals since a time.                  |
   //| Params: from - start; ok - false if history is unavailable.    |
   //| Return: net profit (profit+swap+commission+fee).               |
   //+---------------------------------------------------------------+
   double RealizedSince(const datetime from, bool &ok)
   {
      ok = true;
      if(!HistorySelect(from, TimeCurrent() + QC_SECONDS_PER_DAY))
      {
         ok = false;
         return 0.0;
      }
      double sum = 0.0;
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong deal = HistoryDealGetTicket(i);
         if(deal == 0) continue;
         if(HistoryDealGetInteger(deal, DEAL_MAGIC) != m_cfg.magic) continue;
         if(HistoryDealGetString(deal, DEAL_SYMBOL) != m_cfg.symbol) continue;
         long dtype = HistoryDealGetInteger(deal, DEAL_TYPE);
         if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue;
         sum += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) +
                HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);
      }
      return sum;
   }

   //+---------------------------------------------------------------+
   //| Floating P&L of this EA's open positions. Return: money.       |
   //+---------------------------------------------------------------+
   double FloatingPnl()
   {
      double sum = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_cfg.magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_cfg.symbol) continue;
         sum += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      }
      return sum;
   }

   //+---------------------------------------------------------------+
   //| Loss in account currency of 1 lot moving sl_distance (price).  |
   //| Uses TICK_VALUE_LOSS (falls back to TICK_VALUE).               |
   //| Params: dist - price distance. Return: money, 0 if unknown.    |
   //+---------------------------------------------------------------+
   double LossPerLot(const double dist)
   {
      double tick_size = SymbolInfoDouble(m_cfg.symbol, SYMBOL_TRADE_TICK_SIZE);
      double tick_val  = SymbolInfoDouble(m_cfg.symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      if(tick_val <= 0.0)
         tick_val = SymbolInfoDouble(m_cfg.symbol, SYMBOL_TRADE_TICK_VALUE);
      if(tick_size <= 0.0 || tick_val <= 0.0 || dist <= 0.0)
         return 0.0;
      return dist / tick_size * tick_val;
   }

   //+---------------------------------------------------------------+
   //| Recompute Expected Shortfall (% of balance, positive = loss)   |
   //| from the rolling trade window. Return: none.                   |
   //+---------------------------------------------------------------+
   void RecomputeES()
   {
      m_es_pct = 0.0;
      int n = m_pnl_count;
      if(n <= 0) return;
      double tmp[];
      ArrayResize(tmp, n);
      for(int i = 0; i < n; i++)
         tmp[i] = m_pnl_window[i];
      ArraySort(tmp);                                  // ascending: worst losses first
      double tail = 1.0 - m_cfg.es_confidence / QC_PERCENT;
      int k = (int)MathMax(1.0, MathCeil(n * tail));
      if(k > n) k = n;
      double sum = 0.0;
      for(int i = 0; i < k; i++)
         sum += tmp[i];
      double es = -sum / k;
      m_es_pct = (es > 0.0) ? es : 0.0;
   }

   //+---------------------------------------------------------------+
   //| ES limit active (enough trades and ES above limit)?            |
   //+---------------------------------------------------------------+
   bool ESExceeded()
   {
      return (m_pnl_count >= m_cfg.es_min_trades && m_es_pct > m_cfg.es_limit_pct);
   }

   //+---------------------------------------------------------------+
   //| Total risk (% of balance) at the stop of open positions of     |
   //| this EA. Unprotected positions count as 100% risk.             |
   //+---------------------------------------------------------------+
   double OpenRiskPct(const double balance)
   {
      double money = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_cfg.magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_cfg.symbol) continue;
         double sl = PositionGetDouble(POSITION_SL);
         if(sl <= 0.0)
            return QC_PERCENT;
         double dist = MathAbs(PositionGetDouble(POSITION_PRICE_OPEN) - sl);
         money += PositionGetDouble(POSITION_VOLUME) * LossPerLot(dist);
      }
      if(balance <= 0.0) return QC_PERCENT;
      return money / balance * QC_PERCENT;
   }

   //+---------------------------------------------------------------+
   //| Persist the peak to global variables (skipped in the tester).  |
   //+---------------------------------------------------------------+
   void SavePeak()
   {
      if(m_tester) return;
      GlobalVariableSet(m_gv + QC_GV_PEAK, m_peak_equity);
      GlobalVariableSet(m_gv + QC_GV_PEAK_TIME, (double)m_peak_time);
   }

public:
   CRiskManager()
   {
      m_inited = false;
      m_tester = false;
      m_health = HEALTH_BAD;     // fail closed until the EA reports health
      m_kill = false;
      m_daily_halt = false;
      m_peak_equity = 0.0;
      m_peak_time = 0;
      m_day_start = 0;
      m_day_start_balance = 0.0;
      m_daily_realized = 0.0;
      m_consec_losses = 0;
      m_cooldown_until = 0;
      m_pnl_count = 0;
      m_pnl_head = 0;
      m_es_pct = 0.0;
      m_snap.valid = false;
   }

   //+---------------------------------------------------------------+
   //| Initialize. Loads persisted peak/kill state and today's P&L.   |
   //| Params: cfg - risk config. Return: false => EA must not start. |
   //+---------------------------------------------------------------+
   bool Init(const SRiskConfig &cfg)
   {
      m_cfg = cfg;
      m_inited = false;
      m_tester = (bool)MQLInfoInteger(MQL_TESTER);
      if(m_cfg.symbol == "" || m_cfg.magic == 0)
      {
         LogError("Risk.Init", 0, "symbol or magic invalid");
         return false;
      }
      m_gv = StringFormat("QC_%I64d_%s_", m_cfg.magic, m_cfg.symbol);

      if(m_tester)   // never inherit state from a previous tester run
      {
         GlobalVariableDel(m_gv + QC_GV_PEAK);
         GlobalVariableDel(m_gv + QC_GV_PEAK_TIME);
         GlobalVariableDel(m_gv + QC_GV_KILL);
         GlobalVariableDel(m_gv + QC_GV_EMERGENCY);
      }

      double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      if(equity <= 0.0 || balance <= 0.0)
      {
         LogError("Risk.Init", 0, "equity or balance <= 0");
         return false;
      }
      if(LossPerLot(1.0) <= 0.0)
      {
         LogError("Risk.Init", 0, "tick size/value unavailable for symbol");
         return false;
      }

      ArrayResize(m_pnl_window, QC_ES_WINDOW_MAX);
      m_pnl_count = 0;
      m_pnl_head = 0;
      m_es_pct = 0.0;

      m_peak_equity = equity;
      m_peak_time = TimeCurrent();
      if(GlobalVariableCheck(m_gv + QC_GV_PEAK))
      {
         m_peak_equity = MathMax(GlobalVariableGet(m_gv + QC_GV_PEAK), equity);
         if(GlobalVariableCheck(m_gv + QC_GV_PEAK_TIME))
            m_peak_time = (datetime)GlobalVariableGet(m_gv + QC_GV_PEAK_TIME);
      }
      m_kill = (GlobalVariableCheck(m_gv + QC_GV_KILL) && GlobalVariableGet(m_gv + QC_GV_KILL) != 0.0);

      bool hist_ok = true;
      m_day_start = DayStart(TimeCurrent());
      m_daily_realized = RealizedSince(m_day_start, hist_ok);
      if(!hist_ok)
      {
         LogError("Risk.Init", 0, "HistorySelect failed");
         return false;
      }
      m_day_start_balance = balance - m_daily_realized;
      if(m_day_start_balance <= 0.0)
         m_day_start_balance = balance;
      m_daily_halt = false;
      m_consec_losses = 0;
      m_cooldown_until = 0;

      m_inited = true;
      OnTickUpdate();
      SavePeak();
      LogEvent(EV_INIT, StringFormat("risk_init|peak=%.2f|equity=%.2f|balance=%.2f|day_start_balance=%.2f|kill_latched=%d",
                                     m_peak_equity, equity, balance, m_day_start_balance, (int)m_kill));
      return true;
   }

   //+---------------------------------------------------------------+
   //| Refresh equity, peak, drawdown, time-under-water, daily P&L.   |
   //| Call every tick and every timer event. Return: none.           |
   //+---------------------------------------------------------------+
   void OnTickUpdate()
   {
      if(!m_inited) return;
      double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      datetime now   = TimeCurrent();
      if(equity <= 0.0 || balance <= 0.0 || now == 0)
      {
         m_snap.valid = false;       // fail closed
         return;
      }

      // Day rollover: new daily baseline, release the daily halt
      datetime day = DayStart(now);
      if(day != m_day_start)
      {
         m_day_start = day;
         m_day_start_balance = balance;
         m_daily_realized = 0.0;
         m_daily_halt = false;
      }

      if(equity >= m_peak_equity)
      {
         bool moved = (equity > m_peak_equity);
         m_peak_equity = equity;
         m_peak_time = now;
         if(moved) SavePeak();
      }

      double dd_pct = (1.0 - equity / m_peak_equity) * QC_PERCENT;
      int    period_sec = PeriodSeconds(m_cfg.tf);
      double tuw = (period_sec > 0) ? (double)(now - m_peak_time) / period_sec : 0.0;
      double daily_pnl = m_daily_realized + FloatingPnl();
      double daily_loss_pct = (m_day_start_balance > 0.0) ? (-daily_pnl / m_day_start_balance * QC_PERCENT) : QC_PERCENT;

      if(!m_daily_halt && daily_loss_pct >= m_cfg.daily_loss_pct)
      {
         m_daily_halt = true;
         LogEvent(EV_KILL, StringFormat("daily_halt|daily_loss_pct=%.2f|limit=%.2f", daily_loss_pct, m_cfg.daily_loss_pct));
      }

      m_snap.equity         = equity;
      m_snap.balance        = balance;
      m_snap.peak_equity    = m_peak_equity;
      m_snap.dd_pct         = dd_pct;
      m_snap.tuw_bars       = tuw;
      m_snap.daily_pnl      = daily_pnl;
      m_snap.daily_loss_pct = daily_loss_pct;
      m_snap.es_est         = m_es_pct;
      m_snap.exposure_lots  = SumPositionLots(m_cfg.magic, "");
      m_snap.asof           = now;
      m_snap.tick_ms        = GetTickCount64();
      m_snap.valid          = true;
   }

   //+---------------------------------------------------------------+
   //| Store the data health computed by the EA. Return: none.        |
   //+---------------------------------------------------------------+
   void SetHealth(const ENUM_HEALTH h) { m_health = h; }

   //+---------------------------------------------------------------+
   //| Is the snapshot present and younger than max age?              |
   //+---------------------------------------------------------------+
   bool IsSnapshotFresh()
   {
      if(!m_snap.valid) return false;
      ulong age_ms = GetTickCount64() - m_snap.tick_ms;
      return (age_ms <= (ulong)m_cfg.max_risk_age_sec * 1000);
   }

   //+---------------------------------------------------------------+
   //| Drawdown from equity peak (%). Return: percent.                |
   //+---------------------------------------------------------------+
   double GetCurrentDrawdown() { return m_snap.valid ? m_snap.dd_pct : QC_PERCENT; }

   //+---------------------------------------------------------------+
   //| Hard max drawdown breached? Invalid snapshot counts as breach  |
   //| only for entries (via PreTradeCheck), not for kill/close.      |
   //+---------------------------------------------------------------+
   bool IsDrawdownExceeded()
   {
      return (m_snap.valid && m_snap.dd_pct >= m_cfg.max_dd_pct);
   }

   //+---------------------------------------------------------------+
   //| Daily loss limit breached (halts until next server day)?       |
   //+---------------------------------------------------------------+
   bool IsDailyLossLimitExceeded() { return m_daily_halt; }

   //+---------------------------------------------------------------+
   //| Soft drawdown level reached? (risk% is halved)                 |
   //+---------------------------------------------------------------+
   bool IsSoftDrawdown() { return (m_snap.valid && m_snap.dd_pct >= m_cfg.soft_dd_pct); }

   //+---------------------------------------------------------------+
   //| Loss-streak cooldown running?                                  |
   //+---------------------------------------------------------------+
   bool InCooldown() { return (TimeCurrent() < m_cooldown_until); }

   //+---------------------------------------------------------------+
   //| Open positions of this EA on this symbol. Return: count.       |
   //+---------------------------------------------------------------+
   int CountOpenTrades() { return CountPositions(m_cfg.magic, m_cfg.symbol); }

   //+---------------------------------------------------------------+
   //| Is there room for one more position? Return: bool.             |
   //+---------------------------------------------------------------+
   bool CanOpenNewTrade() { return (CountOpenTrades() < m_cfg.max_trades); }

   //+---------------------------------------------------------------+
   //| Max concurrent trades from config. Return: int.                |
   //+---------------------------------------------------------------+
   int MaxTrades() { return m_cfg.max_trades; }

   //+---------------------------------------------------------------+
   //| Kill switch state: input flag, global variable or latched DD.  |
   //+---------------------------------------------------------------+
   bool KillSwitchActive()
   {
      if(m_kill || m_cfg.emergency_stop) return true;
      string name = m_gv + QC_GV_EMERGENCY;
      return (GlobalVariableCheck(name) && GlobalVariableGet(name) != 0.0);
   }

   //+---------------------------------------------------------------+
   //| Latch the kill switch until the user resets it manually.       |
   //| Params: why - reason text. Return: none.                       |
   //+---------------------------------------------------------------+
   void TriggerKill(const string why)
   {
      if(m_kill) return;
      m_kill = true;
      if(!m_tester)
         GlobalVariableSet(m_gv + QC_GV_KILL, 1.0);
      LogEvent(EV_KILL, StringFormat("kill_latched|why=%s|dd_pct=%.2f|equity=%.2f|peak=%.2f",
                                     why, m_snap.dd_pct, m_snap.equity, m_peak_equity));
   }

   //+---------------------------------------------------------------+
   //| Fractional Kelly cap (upper bound only), edge in R multiples.  |
   //| f = mu / (sigma^2 + mu^2), capped below 1, times fraction.     |
   //| Params: sig - signal with edge_mu/edge_sigma; sl_distance.     |
   //| Return: QC_NO_LIMIT if disabled/edge unknown; 0.0 if f <= 0    |
   //|         (no edge => block); else max lots.                     |
   //+---------------------------------------------------------------+
   double KellyCapLots(const SSignal &sig, const double sl_distance)
   {
      if(m_cfg.kelly_fraction <= 0.0) return QC_NO_LIMIT;
      if(sig.edge_mu == 0.0 && sig.edge_sigma == 0.0) return QC_NO_LIMIT;   // edge unknown
      double denom = sig.edge_sigma * sig.edge_sigma + sig.edge_mu * sig.edge_mu;
      if(denom <= 0.0) return 0.0;
      double f = sig.edge_mu / denom;
      if(f <= 0.0) return 0.0;
      f = MathMin(f, QC_KELLY_MAX_F);                    // 1 + f*R > 0 for R = -1
      double risk_frac = f * m_cfg.kelly_fraction;
      double loss = LossPerLot(sl_distance);
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      if(loss <= 0.0 || balance <= 0.0) return 0.0;
      return balance * risk_frac / loss;
   }

   //+---------------------------------------------------------------+
   //| Lot size = min(risk% lot, Kelly cap, max lot, exposure room),  |
   //| rounded DOWN to broker step. Soft DD / ES soft => risk halved. |
   //| Params: sl_distance - price distance entry->SL; sig - signal.  |
   //| Return: lots, 0.0 if no valid size (do not trade).             |
   //+---------------------------------------------------------------+
   double CalcLots(const double sl_distance, const SSignal &sig)
   {
      if(!m_inited || sl_distance <= 0.0) return 0.0;
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      double loss = LossPerLot(sl_distance);
      if(balance <= 0.0 || loss <= 0.0) return 0.0;

      double risk_pct = m_cfg.risk_percent;
      if(IsSoftDrawdown() || ESExceeded())
         risk_pct *= QC_SOFT_RISK_FACTOR;

      double lots = balance * risk_pct / QC_PERCENT / loss;
      lots = MathMin(lots, m_cfg.max_lot);
      lots = MathMin(lots, KellyCapLots(sig, sl_distance));
      double room = m_cfg.max_exposure_lots - SumPositionLots(m_cfg.magic, "");
      lots = MathMin(lots, room);
      if(lots <= 0.0) return 0.0;
      return NormalizeVolume(m_cfg.symbol, lots);
   }

   //+---------------------------------------------------------------+
   //| Pre-trade check. Fail closed: stale/missing data => STALE.     |
   //| Hard limits block; soft limits block unless soft_override is   |
   //| set (the override is appended to the log).                     |
   //| Params: intent - order to be sent; reason - output text.       |
   //| Return: verdict.                                               |
   //+---------------------------------------------------------------+
   ENUM_RISK_VERDICT PreTradeCheck(const SOrderIntent &intent, string &reason)
   {
      reason = "";
      if(!m_inited)                { reason = "risk manager not initialized"; return RISK_BLOCK_STALE; }
      if(KillSwitchActive())       { reason = "kill switch active";           return RISK_BLOCK_HARD; }
      if(!LogIsHealthy())          { reason = "event log unavailable";        return RISK_BLOCK_STALE; }
      if(!IsSnapshotFresh())       { reason = "risk snapshot stale or invalid"; return RISK_BLOCK_STALE; }
      if(m_health != HEALTH_OK)    { reason = "data health " + HealthName(m_health); return RISK_BLOCK_STALE; }

      // Intent sanity (mandatory SL/TP)
      if(intent.dir == SIG_NONE)             { reason = "no direction";            return RISK_BLOCK_HARD; }
      if(intent.magic != (ulong)m_cfg.magic) { reason = "magic mismatch";          return RISK_BLOCK_HARD; }
      if(intent.lots <= 0.0)                 { reason = "lots <= 0";               return RISK_BLOCK_HARD; }
      if(intent.sl <= 0.0 || intent.tp <= 0.0) { reason = "SL/TP missing";         return RISK_BLOCK_HARD; }

      MqlTick tk;
      if(!SymbolInfoTick(m_cfg.symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
         { reason = "no valid tick"; return RISK_BLOCK_STALE; }
      bool   is_long = (intent.dir == SIG_LONG);
      double entry   = is_long ? tk.ask : tk.bid;

      if(is_long  && !(intent.sl < entry && intent.tp > entry)) { reason = "SL/TP on wrong side (long)";  return RISK_BLOCK_HARD; }
      if(!is_long && !(intent.sl > entry && intent.tp < entry)) { reason = "SL/TP on wrong side (short)"; return RISK_BLOCK_HARD; }

      double point    = SymbolInfoDouble(m_cfg.symbol, SYMBOL_POINT);
      double min_dist = (double)SymbolInfoInteger(m_cfg.symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
      double sl_dist  = MathAbs(entry - intent.sl);
      double tp_dist  = MathAbs(intent.tp - entry);
      // Broker stops level is measured from Bid for buys and Ask for sells (the closing side)
      double stop_ref = is_long ? tk.bid : tk.ask;
      if(MathAbs(stop_ref - intent.sl) < min_dist || MathAbs(intent.tp - stop_ref) < min_dist)
         { reason = StringFormat("SL/TP closer than stops level %.5f", min_dist); return RISK_BLOCK_HARD; }

      // Volume must already be valid and within caps
      if(intent.lots > m_cfg.max_lot + QC_EPS)
         { reason = "lots above max lot"; return RISK_BLOCK_HARD; }
      if(MathAbs(NormalizeVolume(m_cfg.symbol, intent.lots) - intent.lots) > QC_EPS)
         { reason = "lots not valid for broker step/min/max"; return RISK_BLOCK_HARD; }

      // Hard account limits
      if(m_daily_halt)                { reason = "daily loss limit"; return RISK_BLOCK_HARD; }
      if(IsDrawdownExceeded())        { reason = StringFormat("max drawdown %.2f%%", m_snap.dd_pct); return RISK_BLOCK_HARD; }
      if(point <= 0.0)                { reason = "point invalid"; return RISK_BLOCK_STALE; }
      double spread_pts = (tk.ask - tk.bid) / point;
      if(spread_pts > m_cfg.max_spread_points)
         { reason = StringFormat("spread %.1f pts", spread_pts); return RISK_BLOCK_HARD; }
      if(!CanOpenNewTrade())          { reason = "max open trades"; return RISK_BLOCK_HARD; }
      if(SumPositionLots(m_cfg.magic, "") + intent.lots > m_cfg.max_exposure_lots + QC_EPS)
         { reason = "total exposure cap"; return RISK_BLOCK_HARD; }

      // Risk AFTER this order: this trade and total open risk at the stops
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      double loss1   = LossPerLot(sl_dist);
      if(balance <= 0.0 || loss1 <= 0.0) { reason = "cannot compute risk"; return RISK_BLOCK_STALE; }
      double new_risk_pct = intent.lots * loss1 / balance * QC_PERCENT;
      if(new_risk_pct > m_cfg.risk_percent * QC_RISK_TOLERANCE)
         { reason = StringFormat("trade risk %.3f%% > %.3f%%", new_risk_pct, m_cfg.risk_percent); return RISK_BLOCK_HARD; }
      double total_risk_pct = OpenRiskPct(balance) + new_risk_pct;
      if(total_risk_pct > m_cfg.risk_percent * m_cfg.max_trades * QC_RISK_TOLERANCE)
         { reason = StringFormat("total open risk %.3f%%", total_risk_pct); return RISK_BLOCK_HARD; }

      // Margin after this order
      double margin = 0.0;
      ENUM_ORDER_TYPE otype = is_long ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(!OrderCalcMargin(otype, m_cfg.symbol, intent.lots, entry, margin) || margin <= 0.0)
         { reason = "OrderCalcMargin failed"; return RISK_BLOCK_STALE; }
      double used = AccountInfoDouble(ACCOUNT_MARGIN);
      double level_after = m_snap.equity / (used + margin) * QC_PERCENT;
      if(level_after < m_cfg.min_margin_level)
         { reason = StringFormat("margin level after %.0f%%", level_after); return RISK_BLOCK_HARD; }

      // Kelly cap (only when the strategy provides an edge estimate)
      double kcap = KellyCapLots(intent.sig, sl_dist);
      if(kcap <= 0.0)                       { reason = "Kelly fraction <= 0 (no edge)"; return RISK_BLOCK_HARD; }
      if(intent.lots > kcap + QC_EPS)       { reason = "lots above Kelly cap";          return RISK_BLOCK_HARD; }

      // ES hard (soft ES halves risk in CalcLots)
      if(m_pnl_count >= m_cfg.es_min_trades && m_es_pct > m_cfg.es_limit_pct * QC_ES_HARD_MULT)
         { reason = StringFormat("ES %.2f%% hard limit", m_es_pct); return RISK_BLOCK_HARD; }

      // Soft limits
      string soft = "";
      if(m_snap.tuw_bars > m_cfg.max_tuw_bars)
         soft = StringFormat("time under water %.0f bars", m_snap.tuw_bars);
      else if(InCooldown())
         soft = "loss-streak cooldown";
      if(soft != "")
      {
         if(!m_cfg.soft_override)
         {
            reason = "soft limit: " + soft;
            return RISK_BLOCK_SOFT;
         }
         LogEvent(EV_OVERRIDE, "soft_limit_overridden|" + soft);   // appended, never replaces earlier log
      }

      reason = "ok";
      return RISK_ALLOW;
   }

   //+---------------------------------------------------------------+
   //| Record a fully closed trade (called by OrderManager).          |
   //| Updates daily P&L, loss streak/cooldown and the ES window.     |
   //| Params: net_pnl - money incl. swap/commission. Return: none.   |
   //+---------------------------------------------------------------+
   void OnTradeClosed(const double net_pnl)
   {
      if(!m_inited) return;
      m_daily_realized += net_pnl;

      double balance_before = AccountInfoDouble(ACCOUNT_BALANCE) - net_pnl;
      if(balance_before > 0.0)
      {
         m_pnl_window[m_pnl_head] = net_pnl / balance_before * QC_PERCENT;
         m_pnl_head = (m_pnl_head + 1) % QC_ES_WINDOW_MAX;
         if(m_pnl_count < QC_ES_WINDOW_MAX) m_pnl_count++;
         RecomputeES();
      }

      if(net_pnl < 0.0)
      {
         m_consec_losses++;
         if(m_consec_losses >= m_cfg.max_consec_losses)
         {
            m_cooldown_until = TimeCurrent() + (datetime)(m_cfg.cooldown_bars * PeriodSeconds(m_cfg.tf));
            LogEvent(EV_RISK_CHECK, StringFormat("cooldown_started|losses=%d|until=%s", m_consec_losses,
                                               TimeToString(m_cooldown_until, TIME_DATE | TIME_SECONDS)));
            m_consec_losses = 0;
         }
      }
      else
         m_consec_losses = 0;
   }

   //+---------------------------------------------------------------+
   //| Copy of the current snapshot. Return: snapshot.                |
   //+---------------------------------------------------------------+
   SRiskSnapshot Snapshot() { return m_snap; }

   //+---------------------------------------------------------------+
   //| Persist state at shutdown. Return: none.                       |
   //+---------------------------------------------------------------+
   void SaveState() { if(m_inited) SavePeak(); }
};

#endif // QC_RISKMANAGER_MQH
