//+------------------------------------------------------------------+
//| OrderManager.mqh                                                  |
//| QuantCore EA - order submission, state machine, reconciliation    |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//+------------------------------------------------------------------+
#ifndef QC_ORDERMANAGER_MQH
#define QC_ORDERMANAGER_MQH

#include "Types.mqh"
#include "Utils.mqh"
#include "Logger.mqh"
#include "RiskManager.mqh"

const int QC_RETRY_SLEEP_MS = 200;   // pause between retries (live only)

//+------------------------------------------------------------------+
//| COrderManager                                                     |
//| Every order goes: PreTradeCheck -> SL/TP check -> OrderSend ->    |
//| GetLastError/retcode -> state events. Strategy never calls this.  |
//+------------------------------------------------------------------+
class COrderManager
{
private:
   CRiskManager       *m_risk;
   long                m_magic;
   string              m_symbol;
   int                 m_deviation;
   int                 m_max_retries;
   bool                m_inited;
   bool                m_tester;

   ENUM_QC_ORDER_STATE m_state;
   ulong               m_order_seq;
   double              m_req_volume;
   double              m_filled_volume;

   SOrderIntent        m_last_intent;
   bool                m_has_intent;
   datetime            m_send_time;
   ulong               m_send_ms;

   double              m_expected_volume;   // what the EA believes the broker holds
   bool                m_adopted;           // first reconcile adopts existing positions
   ulong               m_last_deal;         // de-duplicates deal events

   //+---------------------------------------------------------------+
   //| Terminal states cannot change. Return: bool.                   |
   //+---------------------------------------------------------------+
   bool IsTerminal(const ENUM_QC_ORDER_STATE s)
   {
      return (s == OS_FILLED || s == OS_CANCELED || s == OS_REJECTED || s == OS_EXPIRED);
   }

   //+---------------------------------------------------------------+
   //| Allowed transitions of the order state machine.                |
   //| Params: from, to. Return: bool.                                |
   //+---------------------------------------------------------------+
   bool IsValidTransition(const ENUM_QC_ORDER_STATE from, const ENUM_QC_ORDER_STATE to)
   {
      if(IsTerminal(from)) return false;
      switch(from)
      {
         case OS_NEW:     return (to == OS_SENT || to == OS_REJECTED);
         case OS_SENT:    return (to == OS_SENT || to == OS_ACK || to == OS_REJECTED ||
                                  to == OS_CANCELED || to == OS_EXPIRED);
         case OS_ACK:     return (to == OS_PARTIAL || to == OS_FILLED || to == OS_CANCELED ||
                                  to == OS_EXPIRED || to == OS_REJECTED);
         case OS_PARTIAL: return (to == OS_FILLED || to == OS_CANCELED || to == OS_EXPIRED);
      }
      return false;
   }

   //+---------------------------------------------------------------+
   //| Move the order to a new state and log exactly one event.       |
   //| Params: to - new state; detail - kv text. Return: false if the |
   //| transition is illegal (logged as an error, state unchanged).   |
   //+---------------------------------------------------------------+
   bool SetState(const ENUM_QC_ORDER_STATE to, const string detail)
   {
      if(!IsValidTransition(m_state, to))
      {
         LogError("OrderState", (int)to, StringFormat("illegal %s->%s order=%I64u",
                  OrderStateName(m_state), OrderStateName(to), m_order_seq));
         return false;
      }
      if(m_filled_volume > m_req_volume + QC_EPS)
         LogError("OrderState", (int)to, "filled volume exceeds requested volume");
      ENUM_QC_ORDER_STATE prev = m_state;
      m_state = to;
      LogEvent(EV_ORDER_STATE, StringFormat("order=%I64u|from=%s|to=%s|req_vol=%.2f|filled_vol=%.2f|%s",
               m_order_seq, OrderStateName(prev), OrderStateName(to), m_req_volume, m_filled_volume, detail));
      return true;
   }

   //+---------------------------------------------------------------+
   //| Retcodes that justify another attempt. Return: bool.           |
   //+---------------------------------------------------------------+
   bool IsRetryable(const uint rc)
   {
      return (rc == TRADE_RETCODE_REQUOTE || rc == TRADE_RETCODE_PRICE_CHANGED ||
              rc == TRADE_RETCODE_TIMEOUT);
   }

   //+---------------------------------------------------------------+
   //| Newest position of this EA on this symbol.                     |
   //| Params: ticket, ptype - outputs. Return: true if found.        |
   //+---------------------------------------------------------------+
   bool FindPosition(ulong &ticket, ENUM_POSITION_TYPE &ptype)
   {
      bool found = false;
      long newest = -1;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         long tm = PositionGetInteger(POSITION_TIME_MSC);
         if(!found || tm > newest)
         {
            found = true;
            newest = tm;
            ticket = t;
            ptype = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         }
      }
      return found;
   }

   //+---------------------------------------------------------------+
   //| Set SL/TP on an existing position (TRADE_ACTION_SLTP).         |
   //| Params: ticket, sl, tp (absolute). Return: true on DONE.       |
   //+---------------------------------------------------------------+
   bool ModifySLTP(const ulong ticket, const double sl, const double tp)
   {
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action   = TRADE_ACTION_SLTP;
      req.position = ticket;
      req.symbol   = m_symbol;
      req.sl       = NormalizePrice(m_symbol, sl);
      req.tp       = NormalizePrice(m_symbol, tp);
      req.magic    = (ulong)m_magic;
      ResetLastError();
      bool sent = OrderSend(req, res);
      int  err  = GetLastError();
      bool ok   = (sent && res.retcode == TRADE_RETCODE_DONE);
      LogEvent(EV_ORDER_STATE, StringFormat("op=modify_sltp|ticket=%I64u|sl=%.5f|tp=%.5f|retcode=%u|last_error=%d|ok=%d",
               ticket, req.sl, req.tp, res.retcode, err, (int)ok));
      if(!ok)
         LogError("ModifySLTP", (int)res.retcode, StringFormat("last_error=%d", err));
      return ok;
   }

   //+---------------------------------------------------------------+
   //| After a fill: guarantee the position has SL and TP. If it has  |
   //| none and cannot be fixed, close it at once (critical).         |
   //| Params: sl, tp - intended protection. Return: true if protected|
   //+---------------------------------------------------------------+
   bool EnsureProtection(const double sl, const double tp)
   {
      ulong ticket = 0;
      ENUM_POSITION_TYPE pt = POSITION_TYPE_BUY;
      if(!FindPosition(ticket, pt))
      {
         LogError("EnsureProtection", 0, "position not found after fill; reconcile will re-check");
         return false;
      }
      if(!PositionSelectByTicket(ticket))
         return false;
      if(PositionGetDouble(POSITION_SL) > 0.0 && PositionGetDouble(POSITION_TP) > 0.0)
         return true;
      LogError("EnsureProtection", 0, StringFormat("CRITICAL position %I64u missing SL/TP, repairing", ticket));
      if(sl > 0.0 && tp > 0.0 && ModifySLTP(ticket, sl, tp))
         return true;
      LogError("EnsureProtection", 0, StringFormat("CRITICAL cannot protect %I64u, closing", ticket));
      ClosePosition(ticket, "unprotected position");
      return false;
   }

public:
   COrderManager()
   {
      m_risk = NULL;
      m_inited = false;
      m_tester = false;
      m_state = OS_REJECTED;       // terminal until the first order begins
      m_order_seq = 0;
      m_req_volume = 0.0;
      m_filled_volume = 0.0;
      m_has_intent = false;
      m_send_time = 0;
      m_send_ms = 0;
      m_expected_volume = 0.0;
      m_adopted = false;
      m_last_deal = 0;
      m_deviation = 0;
      m_max_retries = 0;
      m_magic = 0;
   }

   //+---------------------------------------------------------------+
   //| Initialize. Params: risk - RiskManager used for every order;   |
   //| symbol; magic; deviation (points); max_retries.                |
   //| Return: false => EA must not start.                            |
   //+---------------------------------------------------------------+
   bool Init(CRiskManager *risk, const string symbol, const long magic,
             const int deviation, const int max_retries)
   {
      if(CheckPointer(risk) == POINTER_INVALID || magic == 0 || symbol == "")
      {
         LogError("Orders.Init", 0, "invalid arguments");
         return false;
      }
      m_risk = risk;
      m_symbol = symbol;
      m_magic = magic;
      m_deviation = deviation;
      m_max_retries = max_retries;
      m_tester = (bool)MQLInfoInteger(MQL_TESTER);
      m_inited = true;
      return true;
   }

   //+---------------------------------------------------------------+
   //| Submit an entry order: PreTradeCheck, SL/TP check, OrderSend,  |
   //| GetLastError + retcode, state events, protection check.        |
   //| Params: intent - validated by RiskManager here. Return: true   |
   //| only if the order was filled.                                  |
   //+---------------------------------------------------------------+
   bool Submit(const SOrderIntent &intent)
   {
      if(!m_inited) return false;

      m_last_intent = intent;
      m_has_intent = true;
      m_order_seq++;
      m_state = OS_NEW;
      m_req_volume = intent.lots;
      m_filled_volume = 0.0;
      LogEvent(EV_ORDER_STATE, StringFormat("order=%I64u|from=-|to=NEW|dir=%s|req_vol=%.2f|sl=%.5f|tp=%.5f|decision_price=%.5f|reason=%s",
               m_order_seq, DirName(intent.dir), intent.lots, intent.sl, intent.tp,
               intent.sig.decision_price, intent.sig.reason));

      // Mandatory SL/TP check, no exceptions
      if(intent.sl <= 0.0 || intent.tp <= 0.0 || intent.dir == SIG_NONE || intent.lots <= 0.0)
      {
         SetState(OS_REJECTED, "invalid intent: SL/TP/direction/lots");
         return false;
      }

      ENUM_ORDER_TYPE type = (intent.dir == SIG_LONG) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double lots_before = SumPositionLots(m_magic, m_symbol);

      for(int attempt = 0; attempt <= m_max_retries; attempt++)
      {
         string why;
         ENUM_RISK_VERDICT verdict = m_risk.PreTradeCheck(intent, why);
         LogEvent(EV_RISK_CHECK, StringFormat("order=%I64u|attempt=%d|verdict=%s|reason=%s",
                  m_order_seq, attempt, VerdictName(verdict), why));
         if(verdict != RISK_ALLOW)
         {
            SetState(OS_REJECTED, "pre-trade: " + why);
            return false;
         }

         MqlTick tk;
         if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
         {
            SetState(OS_REJECTED, "no tick for price");
            return false;
         }

         MqlTradeRequest req;
         MqlTradeResult  res;
         ZeroMemory(req);
         ZeroMemory(res);
         req.action       = TRADE_ACTION_DEAL;
         req.symbol       = m_symbol;
         req.volume       = intent.lots;
         req.type         = type;
         req.price        = (type == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
         req.sl           = intent.sl;
         req.tp           = intent.tp;
         req.deviation    = (ulong)m_deviation;
         req.magic        = (ulong)m_magic;
         req.comment      = intent.comment;
         req.type_filling = GetFillingMode(m_symbol);

         SetState(OS_SENT, StringFormat("attempt=%d|price=%.5f", attempt, req.price));
         m_send_time = TimeTradeServer();
         m_send_ms   = GetTickCount64();

         ResetLastError();
         bool sent = OrderSend(req, res);
         int  err  = GetLastError();
         uint rc   = res.retcode;

         if(sent && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL))
         {
            m_filled_volume = res.volume;
            SetState(OS_ACK, StringFormat("retcode=%u|last_error=%d|deal=%I64u|order_ticket=%I64u", rc, err, res.deal, res.order));
            if(rc == TRADE_RETCODE_DONE_PARTIAL || res.volume < req.volume - QC_EPS)
               SetState(OS_PARTIAL, StringFormat("filled=%.2f of %.2f, remainder canceled", res.volume, req.volume));
            SetState(OS_FILLED, StringFormat("fill_price=%.5f", res.price));
            EnsureProtection(intent.sl, intent.tp);
            m_expected_volume = SumPositionLots(m_magic, m_symbol);
            return true;
         }

         LogError("OrderSend", (int)rc, StringFormat("last_error=%d|comment=%s|attempt=%d", err, res.comment, attempt));

         // A timeout may hide an executed order: check before retrying (avoid duplicates)
         if(rc == TRADE_RETCODE_TIMEOUT && SumPositionLots(m_magic, m_symbol) > lots_before + QC_EPS)
         {
            m_filled_volume = SumPositionLots(m_magic, m_symbol) - lots_before;
            SetState(OS_ACK, "retcode=timeout but position found");
            SetState(OS_FILLED, "filled despite timeout");
            EnsureProtection(intent.sl, intent.tp);
            m_expected_volume = SumPositionLots(m_magic, m_symbol);
            return true;
         }

         if(IsRetryable(rc) && attempt < m_max_retries)
         {
            if(!m_tester) Sleep(QC_RETRY_SLEEP_MS);
            continue;
         }
         SetState(OS_REJECTED, StringFormat("retcode=%u|last_error=%d|%s", rc, err, res.comment));
         return false;
      }
      SetState(OS_REJECTED, "retries exhausted");
      return false;
   }

   //+---------------------------------------------------------------+
   //| Close one position at market. Retries only retryable retcodes. |
   //| Params: ticket - position; why - reason for the log.           |
   //| Return: true when the position is closed.                      |
   //+---------------------------------------------------------------+
   bool ClosePosition(const ulong ticket, const string why)
   {
      if(!m_inited) return false;
      for(int attempt = 0; attempt <= m_max_retries; attempt++)
      {
         if(!PositionSelectByTicket(ticket))
            return true;                                   // already gone
         if(PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != m_symbol)
         {
            LogError("ClosePosition", 0, "ticket does not belong to this EA");
            return false;
         }
         ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double vol = PositionGetDouble(POSITION_VOLUME);

         MqlTick tk;
         if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
         {
            LogError("ClosePosition", 0, "no tick");
            return false;
         }

         MqlTradeRequest req;
         MqlTradeResult  res;
         ZeroMemory(req);
         ZeroMemory(res);
         req.action       = TRADE_ACTION_DEAL;
         req.position     = ticket;
         req.symbol       = m_symbol;
         req.volume       = vol;
         req.type         = (pt == POSITION_TYPE_BUY) ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;
         req.price        = (pt == POSITION_TYPE_BUY) ? tk.bid : tk.ask;
         req.deviation    = (ulong)m_deviation;
         req.magic        = (ulong)m_magic;
         req.comment      = "QC close";
         req.type_filling = GetFillingMode(m_symbol);

         ResetLastError();
         bool sent = OrderSend(req, res);
         int  err  = GetLastError();
         uint rc   = res.retcode;
         LogEvent(EV_ORDER_STATE, StringFormat("op=close|ticket=%I64u|vol=%.2f|why=%s|retcode=%u|last_error=%d|attempt=%d",
                  ticket, vol, why, rc, err, attempt));

         if(sent && rc == TRADE_RETCODE_DONE)
            return true;
         if(sent && rc == TRADE_RETCODE_DONE_PARTIAL)
            continue;                                      // close the remainder next loop
         LogError("ClosePosition", (int)rc, StringFormat("last_error=%d|comment=%s", err, res.comment));
         if(IsRetryable(rc) && attempt < m_max_retries)
         {
            if(!m_tester) Sleep(QC_RETRY_SLEEP_MS);
            continue;
         }
         return false;
      }
      return !PositionSelectByTicket(ticket);
   }

   //+---------------------------------------------------------------+
   //| Close every position of this EA (kill switch / weekend).       |
   //| Params: why - reason. Return: true if none remain.             |
   //+---------------------------------------------------------------+
   bool CloseAll(const string why)
   {
      if(!m_inited) return false;
      bool all = true;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         if(!ClosePosition(t, why))
            all = false;
      }
      return all;
   }

   //+---------------------------------------------------------------+
   //| Find this EA's position. Params: ticket, dir - outputs.        |
   //| Return: true if one exists (newest one if several).            |
   //+---------------------------------------------------------------+
   bool GetPosition(ulong &ticket, ENUM_SIGNAL_DIR &dir)
   {
      ENUM_POSITION_TYPE pt = POSITION_TYPE_BUY;
      if(!FindPosition(ticket, pt))
      {
         dir = SIG_NONE;
         return false;
      }
      dir = (pt == POSITION_TYPE_BUY) ? SIG_LONG : SIG_SHORT;
      return true;
   }

   //+---------------------------------------------------------------+
   //| Compare the EA's belief with the broker: SL/TP present, volume |
   //| as expected, count within limits. Repairs or closes unsafe     |
   //| positions. The first call adopts existing positions.           |
   //| Return: true if no break was found.                            |
   //+---------------------------------------------------------------+
   bool Reconcile()
   {
      if(!m_inited) return false;
      bool ok = true;
      int    count = 0;
      double vol = 0.0;

      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         count++;
         vol += PositionGetDouble(POSITION_VOLUME);
         double sl = PositionGetDouble(POSITION_SL);
         double tp = PositionGetDouble(POSITION_TP);
         if(sl <= 0.0 || tp <= 0.0)
         {
            ok = false;
            LogEvent(EV_RECONCILE, StringFormat("break=missing_sl_tp|ticket=%I64u|sl=%.5f|tp=%.5f", t, sl, tp));
            ENUM_SIGNAL_DIR pdir = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? SIG_LONG : SIG_SHORT;
            bool fixed = false;
            if(m_has_intent && m_last_intent.dir == pdir && m_last_intent.sl > 0.0 && m_last_intent.tp > 0.0)
               fixed = ModifySLTP(t, m_last_intent.sl, m_last_intent.tp);
            if(!fixed)
               ClosePosition(t, "reconcile: unprotected position");
         }
      }

      if(m_adopted && MathAbs(vol - m_expected_volume) > QC_EPS)
      {
         ok = false;
         LogEvent(EV_RECONCILE, StringFormat("break=volume|expected=%.2f|broker=%.2f", m_expected_volume, vol));
      }
      if(count > m_risk.MaxTrades())
      {
         ok = false;
         LogEvent(EV_RECONCILE, StringFormat("break=position_count|count=%d|max=%d", count, m_risk.MaxTrades()));
         m_risk.TriggerKill("reconcile: open positions exceed max trades");
      }

      m_expected_volume = vol;      // adopt the broker's state after logging any break
      m_adopted = true;
      LogEvent(EV_RECONCILE, StringFormat("result=%s|positions=%d|volume=%.2f", ok ? "ok" : "break", count, vol));
      return ok;
   }

   //+---------------------------------------------------------------+
   //| Trade transaction handler: logs fills with execution cost and  |
   //| closed positions, and feeds closed-trade P&L to RiskManager.   |
   //| Params: standard OnTradeTransaction arguments. Return: none.   |
   //+---------------------------------------------------------------+
   void OnTradeTransaction(const MqlTradeTransaction &trans,
                           const MqlTradeRequest &request,
                           const MqlTradeResult &result)
   {
      if(!m_inited) return;
      if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
      ulong deal = trans.deal;
      if(deal == 0 || deal == m_last_deal) return;
      if(!HistoryDealSelect(deal))
      {
         LogError("OnTradeTransaction", 0, StringFormat("HistoryDealSelect failed deal=%I64u", deal));
         return;
      }
      if(HistoryDealGetInteger(deal, DEAL_MAGIC) != m_magic) return;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != m_symbol) return;
      m_last_deal = deal;

      ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal, DEAL_ENTRY);
      double   price  = HistoryDealGetDouble(deal, DEAL_PRICE);
      double   volume = HistoryDealGetDouble(deal, DEAL_VOLUME);
      datetime dtime  = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
      ulong    pos_id = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      string   reason = EnumToString((ENUM_DEAL_REASON)HistoryDealGetInteger(deal, DEAL_REASON));

      if(entry == DEAL_ENTRY_IN)
      {
         // Execution cost: implementation shortfall = (fill - decision) x direction (positive = cost)
         double shortfall = 0.0;
         double latency_ms = 0.0;
         if(m_has_intent && m_last_intent.sig.decision_price > 0.0)
            shortfall = (price - m_last_intent.sig.decision_price) * (double)m_last_intent.dir;
         if(m_send_ms > 0)
            latency_ms = (double)(GetTickCount64() - m_send_ms);
         LogEvent(EV_FILL, StringFormat("deal=%I64u|position=%I64u|vol=%.2f|fill_price=%.5f|decision_price=%.5f|shortfall=%.5f|send_time=%s|fill_time=%s|latency_ms=%.0f",
                  deal, pos_id, volume, price,
                  m_has_intent ? m_last_intent.sig.decision_price : 0.0, shortfall,
                  TimeToString(m_send_time, TIME_DATE | TIME_SECONDS),
                  TimeToString(dtime, TIME_DATE | TIME_SECONDS), latency_ms));
      }
      else
      {
         bool still_open = PositionSelectByIdentifier(pos_id);
         if(still_open || entry == DEAL_ENTRY_INOUT)
         {
            LogEvent(EV_POSITION_CLOSE, StringFormat("partial=1|deal=%I64u|position=%I64u|vol=%.2f|price=%.5f|reason=%s",
                     deal, pos_id, volume, price, reason));
         }
         else
         {
            // Position fully closed: net result of all deals of the position
            double net = 0.0;
            if(HistorySelectByPosition(pos_id))
            {
               int total = HistoryDealsTotal();
               for(int i = 0; i < total; i++)
               {
                  ulong d = HistoryDealGetTicket(i);
                  if(d == 0) continue;
                  net += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) +
                         HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_FEE);
               }
            }
            else
               LogError("OnTradeTransaction", 0, "HistorySelectByPosition failed");
            LogEvent(EV_POSITION_CLOSE, StringFormat("deal=%I64u|position=%I64u|vol=%.2f|close_price=%.5f|net_pnl=%.2f|reason=%s",
                     deal, pos_id, volume, price, net, reason));
            m_risk.OnTradeClosed(net);
         }
      }
      m_expected_volume = SumPositionLots(m_magic, m_symbol);
   }
};

#endif // QC_ORDERMANAGER_MQH
