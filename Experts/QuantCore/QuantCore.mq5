//+------------------------------------------------------------------+
//| QuantCore.mq5                                                     |
//| QuantCore EA - orchestration only (no strategy logic)             |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//+------------------------------------------------------------------+
#property copyright "QuantCore"
#property version   "1.00"
#property description "Pluggable strategy EA (Donchian baseline, TrendlineMTF) with fail-closed risk layer."
#property description "Not validated. Do not run live before the validation plan in docs/ARCHITECTURE.md."

#include "Types.mqh"
#include "Utils.mqh"
#include "Logger.mqh"
#include "RiskManager.mqh"
#include "OrderManager.mqh"
#include "Strategy.mqh"

//--- General
input group "General"
input long             InpMagic            = 20261201;       // Magic number (must differ from GridAI 20260501)
input ENUM_STRATEGY_ID InpStrategyId       = STRAT_DONCHIAN; // Strategy
input ENUM_TIMEFRAMES  InpTimeframe        = PERIOD_H1;      // EA timeframe (Donchian: H1; TrendlineMTF: must be M5)
input bool             InpEmergencyStop    = false;          // Emergency stop: close all and stop trading
input bool             InpKillClosesAll    = true;           // Kill/daily halt closes open positions (false = only stop new entries)
input string           InpComment          = "QC";           // Order comment

//--- Risk
input group "Risk"
input double InpRiskPercent      = 0.5;     // Risk % of balance per trade
input double InpMaxDrawdownPct   = 15.0;    // Max drawdown % from equity peak (hard, latched)
input double InpSoftDrawdownPct  = 8.0;     // Soft drawdown % (risk halved)
input double InpDailyLossPct     = 3.0;     // Daily loss % of start-of-day balance (halt for the day)
input int    InpMaxTrades        = 1;       // Max simultaneous positions
input int    InpMaxConsecLosses  = 4;       // Consecutive losses before cooldown
input int    InpCooldownBars     = 24;      // Cooldown length in bars
input double InpKellyFraction    = 0.25;    // Fraction of Kelly used as upper cap (0 = off)
input double InpMaxLot           = 1.0;     // Max lot per order
input double InpMaxExposureLots  = 1.0;     // Max total lots of this EA
input double InpMinMarginLevel   = 300.0;   // Min margin level % after opening
input int    InpMaxTUWBars       = 1500;    // Max time under water in bars (soft stop)
input double InpESConfidence     = 97.5;    // ES confidence %
input double InpESLimitPct       = 2.5;     // ES limit, % of balance per trade
input int    InpESMinTrades      = 50;      // Min closed trades before ES is used
input int    InpMaxRiskAgeSec    = 5;       // Max risk snapshot age in seconds (older = fail closed)
input bool   InpSoftOverride     = false;   // Override soft limits (logged)

//--- Strategy
input group "Strategy (Donchian)"
input int    InpNEntry           = 20;      // Donchian entry period
input int    InpNExit            = 10;      // Donchian exit period (< entry)
input int    InpATRPeriod        = 14;      // ATR period
input double InpSLATR            = 2.0;     // SL = ATR x
input double InpTPATR            = 4.0;     // TP = ATR x
input double InpATRMinPts        = 0.0;     // ATR min filter in points (0 = off)
input double InpATRMaxPts        = 0.0;     // ATR max filter in points (0 = off)
input bool   InpAllowShort       = true;    // Allow short trades
input int    InpParamSetCount    = 1;       // Number of parameter sets optimized (for Deflated Sharpe)

//--- Strategy: Trendline MTF (H1 direction, M15 zone, M5 trigger; set InpTimeframe = M5)
input group "Strategy (TrendlineMTF)"
input ENUM_TL_MODE InpTLMode         = TLM_BOTH; // Mode: bounce / break+retest / both
input int    InpTLSwingN         = 3;       // Fractal bars each side (H1, M15 swings)
input int    InpTLMinorN         = 2;       // Fractal bars each side (M5 minor swings)
input int    InpTLATRPeriod      = 14;      // ATR period (M15)
input double InpTLTolATR         = 0.25;    // Line/break tolerance in ATR
input double InpTLZoneATR        = 0.5;     // Max pullback/retest distance to line/zone in ATR
input double InpTLMaxEntryATR    = 1.5;     // Max entry distance from line/zone in ATR
input double InpTLConfluence     = 1.5;     // Relax factor when old S-R coincides with the line (1 = off)
input double InpTLSLBufATR       = 0.2;     // SL buffer beyond swing in ATR
input double InpTLMinRR          = 1.5;     // Min reward/risk (else no trade)
input double InpTLFallbackRR     = 2.0;     // RR when no next S-R level (>= min RR)
input int    InpTLPullbackBars   = 36;      // M5 bars scanned for the pullback
input int    InpTLBreakMaxBars   = 16;      // Max age of the M15 break in M15 bars (mode 2)

//--- Session
input group "Session (server time)"
input int    InpStartHour        = 7;       // Session start hour
input int    InpEndHour          = 20;      // Session end hour
input int    InpFridayCutHour    = 18;      // No new entries on Friday from this hour
input int    InpFridayFlatHour   = 21;      // Close positions on Friday from this hour
input bool   InpCloseBeforeWeekend = true;  // Flatten before the weekend
input bool   InpUseNewsFilter    = false;   // News blackout filter
input int    InpNewsBlackoutMin  = 30;      // Blackout +- minutes
input string InpNewsTimes        = "";      // Daily event times "HH:MM,HH:MM" (server time)

//--- Data
input group "Data health"
input double InpMaxSpreadPoints  = 40.0;    // Max spread in points
input int    InpMaxTickAgeSec    = 10;      // Max tick age in seconds
input double InpMaxJumpATR       = 3.0;     // Max one-tick jump in average bar ranges

//--- Execution
input group "Execution"
input int    InpDeviation        = 30;      // Max slippage in points
input int    InpMaxRetries       = 2;       // Retries for requote/price changed/timeout
input int    InpReconcileMin     = 5;       // Reconciliation interval in minutes

//--- Log
input group "Log"
input bool   InpLogToFile        = true;    // Write CSV event log
input bool   InpLogHashChain     = false;   // Hash chain (tamper-evident)
input string InpRunId            = "";      // Run id (empty = auto)

//--- Constants
const double QC_MAX_RISK_PCT_INPUT = 2.0;   // upper bound accepted for InpRiskPercent
const int    QC_TIMER_SECONDS      = 1;     // watchdog period

//--- Global state
CRiskManager  g_risk;
COrderManager g_orders;
IStrategy    *g_strategy = NULL;
SSessionCfg   g_session;
SHealthCfg    g_health_cfg;
ENUM_HEALTH   g_last_health = HEALTH_BAD;
bool          g_ready = false;
datetime      g_last_reconcile = 0;
string        g_param_hash = "";

//+------------------------------------------------------------------+
//| Validate EA inputs. Return: false => INIT_PARAMETERS_INCORRECT.   |
//+------------------------------------------------------------------+
bool ValidateInputs()
{
   string err = "";
   if(InpMagic == 0)                                   err = "InpMagic must not be 0";
   else if(InpRiskPercent <= 0.0 || InpRiskPercent > QC_MAX_RISK_PCT_INPUT) err = "InpRiskPercent must be in (0,2]";
   else if(InpMaxDrawdownPct <= InpSoftDrawdownPct)    err = "InpMaxDrawdownPct must be > InpSoftDrawdownPct";
   else if(InpSoftDrawdownPct <= 0.0)                  err = "InpSoftDrawdownPct must be > 0";
   else if(InpDailyLossPct <= 0.0)                     err = "InpDailyLossPct must be > 0";
   else if(InpStrategyId == STRAT_DONCHIAN && InpNExit >= InpNEntry)  err = "InpNExit must be < InpNEntry";
   else if(InpStrategyId == STRAT_DONCHIAN && (InpSLATR <= 0.0 || InpTPATR <= 0.0)) err = "InpSLATR and InpTPATR must be > 0";
   else if(InpStrategyId == STRAT_TRENDLINE_MTF && InpTimeframe != PERIOD_M5) err = "TrendlineMTF requires InpTimeframe = M5";
   else if(InpStrategyId == STRAT_TRENDLINE_MTF && (InpTLSwingN < 1 || InpTLMinorN < 1 || InpTLATRPeriod < 1 ||
           InpTLTolATR < 0.0 || InpTLZoneATR <= 0.0 || InpTLMaxEntryATR <= 0.0 || InpTLConfluence < 1.0 ||
           InpTLSLBufATR < 0.0 || InpTLMinRR <= 0.0 || InpTLFallbackRR < InpTLMinRR ||
           InpTLPullbackBars < 3 || InpTLBreakMaxBars < 1)) err = "invalid TrendlineMTF inputs";
   else if(InpMaxTrades < 1)                           err = "InpMaxTrades must be >= 1";
   else if(InpMaxLot <= 0.0 || InpMaxExposureLots <= 0.0) err = "max lot / exposure must be > 0";
   else if(InpKellyFraction < 0.0 || InpKellyFraction > 1.0) err = "InpKellyFraction must be in [0,1]";
   else if(InpESConfidence <= 50.0 || InpESConfidence >= QC_PERCENT) err = "InpESConfidence must be in (50,100)";
   else if(InpMaxRiskAgeSec < 1)                       err = "InpMaxRiskAgeSec must be >= 1";
   else if(InpStartHour < 0 || InpStartHour > 23 || InpEndHour < 0 || InpEndHour > 24) err = "session hours out of range";
   else if(InpFridayFlatHour < InpFridayCutHour)       err = "InpFridayFlatHour must be >= InpFridayCutHour";
   else if(InpMaxSpreadPoints <= 0.0 || InpMaxTickAgeSec < 1) err = "data health limits must be > 0";
   else if(InpMaxRetries < 0 || InpDeviation < 0)      err = "execution inputs must be >= 0";
   else if(InpReconcileMin < 1)                        err = "InpReconcileMin must be >= 1";
   if(err != "")
   {
      Print("QuantCore: invalid input: ", err);
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Check symbol and account capabilities. Return: false => fail init.|
//+------------------------------------------------------------------+
bool ValidateEnvironment()
{
   if(!SymbolSelect(_Symbol, true))
   {
      Print("QuantCore: SymbolSelect failed err=", GetLastError());
      return false;
   }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED) ||
      !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
   {
      Print("QuantCore: trading is not allowed for this terminal/account/EA");
      return false;
   }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
   {
      Print("QuantCore: symbol trade mode is not FULL");
      return false;
   }
   if(SymbolInfoInteger(_Symbol, SYMBOL_DIGITS) <= 0 ||
      SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE) <= 0.0 ||
      SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE) <= 0.0 ||
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) <= 0.0 ||
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP) <= 0.0 ||
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX) <= 0.0)
   {
      Print("QuantCore: symbol contract data incomplete (digits/tick/volume)");
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Text of all inputs, used for the parameter hash and PARAMS log.   |
//+------------------------------------------------------------------+
string BuildParamString()
{
   return StringFormat("magic=%I64d|strat=%d|tf=%d|risk=%.3f|maxdd=%.2f|softdd=%.2f|daily=%.2f|maxtrades=%d|consec=%d|cooldown=%d|kelly=%.2f|maxlot=%.2f|maxexp=%.2f|margin=%.0f|tuw=%d|esconf=%.1f|eslim=%.2f|esmin=%d|riskage=%d|softovr=%d|" +
                       "nentry=%d|nexit=%d|atr=%d|slatr=%.2f|tpatr=%.2f|atrmin=%.1f|atrmax=%.1f|short=%d|sets=%d|" +
                       "start=%d|end=%d|frcut=%d|frflat=%d|wkend=%d|news=%d|newsmin=%d|newstimes=%s|" +
                       "spread=%.1f|tickage=%d|jump=%.2f|dev=%d|retries=%d|recmin=%d|killcloses=%d|" +
                       "tlmode=%d|tlswing=%d|tlminor=%d|tlatr=%d|tltol=%.3f|tlzone=%.3f|tlentry=%.3f|tlconf=%.3f|tlslbuf=%.3f|tlminrr=%.3f|tlfbrr=%.3f|tlpull=%d|tlbreak=%d",
                       InpMagic, (int)InpStrategyId, (int)InpTimeframe, InpRiskPercent, InpMaxDrawdownPct,
                       InpSoftDrawdownPct, InpDailyLossPct, InpMaxTrades, InpMaxConsecLosses, InpCooldownBars,
                       InpKellyFraction, InpMaxLot, InpMaxExposureLots, InpMinMarginLevel, InpMaxTUWBars,
                       InpESConfidence, InpESLimitPct, InpESMinTrades, InpMaxRiskAgeSec, (int)InpSoftOverride,
                       InpNEntry, InpNExit, InpATRPeriod, InpSLATR, InpTPATR, InpATRMinPts, InpATRMaxPts,
                       (int)InpAllowShort, InpParamSetCount,
                       InpStartHour, InpEndHour, InpFridayCutHour, InpFridayFlatHour, (int)InpCloseBeforeWeekend,
                       (int)InpUseNewsFilter, InpNewsBlackoutMin, InpNewsTimes,
                       InpMaxSpreadPoints, InpMaxTickAgeSec, InpMaxJumpATR, InpDeviation, InpMaxRetries,
                       InpReconcileMin, (int)InpKillClosesAll,
                       (int)InpTLMode, InpTLSwingN, InpTLMinorN, InpTLATRPeriod, InpTLTolATR, InpTLZoneATR,
                       InpTLMaxEntryATR, InpTLConfluence, InpTLSLBufATR, InpTLMinRR, InpTLFallbackRR,
                       InpTLPullbackBars, InpTLBreakMaxBars);
}

//+------------------------------------------------------------------+
//| Safety checks shared by OnTick and OnTimer: kill switch, drawdown,|
//| daily loss, weekend flatten.                                      |
//| Return: true if normal processing may continue.                   |
//+------------------------------------------------------------------+
bool RunGuards()
{
   if(g_risk.KillSwitchActive())
   {
      if(InpKillClosesAll) g_orders.CloseAll("kill switch");
      return false;
   }

   g_risk.OnTickUpdate();

   if(g_risk.IsDrawdownExceeded())
   {
      g_risk.TriggerKill("max drawdown from equity peak");
      if(InpKillClosesAll) g_orders.CloseAll("max drawdown");
      return false;
   }
   if(g_risk.IsDailyLossLimitExceeded())
   {
      if(InpKillClosesAll) g_orders.CloseAll("daily loss limit");
      return false;
   }
   if(IsWeekendFlatTime(TimeTradeServer(), g_session))
   {
      g_orders.CloseAll("weekend flatten");
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Build and submit an entry order from a strategy signal.           |
//| Params: s - ENTRY signal (decision_price is overwritten with the  |
//|         executable quote). Return: none.                          |
//+------------------------------------------------------------------+
void HandleEntry(SSignal &s)
{
   if(!IsTradingSession(TimeTradeServer(), g_session))
   {
      LogEvent(EV_RISK_CHECK, "entry skipped: outside session or Friday cut");
      return;
   }
   if(IsNewsBlackout(TimeTradeServer(), g_session))
   {
      LogEvent(EV_RISK_CHECK, "entry skipped: news blackout");
      return;
   }
   if(!g_risk.CanOpenNewTrade())
   {
      LogEvent(EV_RISK_CHECK, "entry skipped: max open trades");
      return;
   }
   if(s.sl_distance <= 0.0 || s.tp_distance <= 0.0 || s.dir == SIG_NONE)
   {
      LogError("HandleEntry", 0, "strategy returned ENTRY without direction or SL/TP distance");
      return;
   }

   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
   {
      LogError("HandleEntry", 0, "no valid tick");
      return;
   }

   bool   is_long = (s.dir == SIG_LONG);
   double price   = is_long ? tk.ask : tk.bid;
   double sl      = NormalizePrice(_Symbol, is_long ? price - s.sl_distance : price + s.sl_distance);
   double tp      = NormalizePrice(_Symbol, is_long ? price + s.tp_distance : price - s.tp_distance);
   if(sl <= 0.0 || tp <= 0.0)
   {
      LogError("HandleEntry", 0, "computed SL/TP not positive");
      return;
   }

   s.decision_price = price;   // executable quote at decision, base for implementation shortfall
   double lots = g_risk.CalcLots(MathAbs(price - sl), s);
   if(lots <= 0.0)
   {
      LogEvent(EV_RISK_CHECK, StringFormat("entry skipped: lots=0 (below broker min, no edge or exposure cap)|sl_dist=%.5f", MathAbs(price - sl)));
      return;
   }

   SOrderIntent intent;
   ResetIntent(intent);
   intent.dir     = s.dir;
   intent.lots    = lots;
   intent.sl      = sl;
   intent.tp      = tp;
   intent.magic   = (ulong)InpMagic;
   intent.comment = InpComment;
   intent.sig     = s;

   g_orders.Submit(intent);   // PreTradeCheck, GetLastError and logging happen inside
}

//+------------------------------------------------------------------+
//| Expert initialization                                             |
//+------------------------------------------------------------------+
int OnInit()
{
   g_ready = false;

   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;
   if(!ValidateEnvironment())
      return INIT_FAILED;

   // Configs
   g_health_cfg.max_spread_points = InpMaxSpreadPoints;
   g_health_cfg.max_tick_age_sec  = InpMaxTickAgeSec;
   g_health_cfg.max_jump_atr      = InpMaxJumpATR;

   g_session.start_hour           = InpStartHour;
   g_session.end_hour             = InpEndHour;
   g_session.friday_cut_hour      = InpFridayCutHour;
   g_session.friday_flat_hour     = InpFridayFlatHour;
   g_session.close_before_weekend = InpCloseBeforeWeekend;
   g_session.use_news_filter      = InpUseNewsFilter;
   g_session.news_blackout_min    = InpNewsBlackoutMin;
   g_session.news_times           = InpNewsTimes;

   SStrategyCfg scfg;
   scfg.n_entry         = InpNEntry;
   scfg.n_exit          = InpNExit;
   scfg.atr_period      = InpATRPeriod;
   scfg.sl_atr          = InpSLATR;
   scfg.tp_atr          = InpTPATR;
   scfg.atr_min_pts     = InpATRMinPts;
   scfg.atr_max_pts     = InpATRMaxPts;
   scfg.allow_short     = InpAllowShort;
   scfg.param_set_count = InpParamSetCount;

   STrendlineCfg tcfg;
   tcfg.mode             = InpTLMode;
   tcfg.swing_n          = InpTLSwingN;
   tcfg.minor_n          = InpTLMinorN;
   tcfg.atr_period       = InpTLATRPeriod;
   tcfg.tol_atr          = InpTLTolATR;
   tcfg.zone_atr         = InpTLZoneATR;
   tcfg.max_entry_atr    = InpTLMaxEntryATR;
   tcfg.confluence_relax = InpTLConfluence;
   tcfg.sl_buf_atr       = InpTLSLBufATR;
   tcfg.min_rr           = InpTLMinRR;
   tcfg.fallback_rr      = InpTLFallbackRR;
   tcfg.pullback_bars    = InpTLPullbackBars;
   tcfg.break_max_bars   = InpTLBreakMaxBars;
   tcfg.allow_short      = InpAllowShort;
   tcfg.param_set_count  = InpParamSetCount;

   SRiskConfig rcfg;
   rcfg.symbol            = _Symbol;
   rcfg.tf                = InpTimeframe;
   rcfg.magic             = InpMagic;
   rcfg.risk_percent      = InpRiskPercent;
   rcfg.max_dd_pct        = InpMaxDrawdownPct;
   rcfg.soft_dd_pct       = InpSoftDrawdownPct;
   rcfg.daily_loss_pct    = InpDailyLossPct;
   rcfg.max_trades        = InpMaxTrades;
   rcfg.max_consec_losses = InpMaxConsecLosses;
   rcfg.cooldown_bars     = InpCooldownBars;
   rcfg.kelly_fraction    = InpKellyFraction;
   rcfg.max_lot           = InpMaxLot;
   rcfg.max_exposure_lots = InpMaxExposureLots;
   rcfg.min_margin_level  = InpMinMarginLevel;
   rcfg.max_tuw_bars      = InpMaxTUWBars;
   rcfg.es_confidence     = InpESConfidence;
   rcfg.es_limit_pct      = InpESLimitPct;
   rcfg.es_min_trades     = InpESMinTrades;
   rcfg.max_risk_age_sec  = InpMaxRiskAgeSec;
   rcfg.max_spread_points = InpMaxSpreadPoints;
   rcfg.emergency_stop    = InpEmergencyStop;
   rcfg.soft_override     = InpSoftOverride;

   // Log first: if the log cannot be written we do not trade
   string param_text = BuildParamString();
   g_param_hash = HashString(param_text);
   string run_id = InpRunId;
   if(run_id == "")
      run_id = StringFormat("%s_%I64d", TimeToString(TimeLocal(), TIME_DATE | TIME_SECONDS), (long)GetTickCount64());
   if(!LogInit(run_id, g_param_hash, QC_RULE_VERSION, _Symbol, InpMagic, InpLogToFile, InpLogHashChain))
      return INIT_FAILED;
   LogEvent(EV_INIT, StringFormat("EA start|build=%d|tester=%d|account=%I64d|currency=%s|margin_mode=%d",
            (int)TerminalInfoInteger(TERMINAL_BUILD), (int)MQLInfoInteger(MQL_TESTER),
            AccountInfoInteger(ACCOUNT_LOGIN), AccountInfoString(ACCOUNT_CURRENCY),
            (int)AccountInfoInteger(ACCOUNT_MARGIN_MODE)));
   LogEvent(EV_PARAMS, param_text);

   // Strategy
   g_strategy = CreateStrategy(InpStrategyId, scfg, tcfg);
   if(g_strategy == NULL)
   {
      LogError("OnInit", 0, "CreateStrategy returned NULL");
      LogClose();
      return INIT_FAILED;
   }
   if(!g_strategy.Init(_Symbol, InpTimeframe))
   {
      LogError("OnInit", 0, "strategy Init failed");
      delete g_strategy;
      g_strategy = NULL;
      LogClose();
      return INIT_FAILED;
   }
   int have_bars = Bars(_Symbol, InpTimeframe);
   if(have_bars < g_strategy.WarmupBars())
   {
      LogError("OnInit", 0, StringFormat("history too short: bars=%d need=%d (retry after history loads)", have_bars, g_strategy.WarmupBars()));
      g_strategy.Deinit();
      delete g_strategy;
      g_strategy = NULL;
      LogClose();
      return INIT_FAILED;
   }
   LogEvent(EV_PARAMS, StringFormat("strategy=%s|strategy_hash=%s|param_sets=%d|warmup=%d",
            g_strategy.Name(), g_strategy.ParamHash(), g_strategy.ParamSetCount(), g_strategy.WarmupBars()));

   // Risk and orders
   if(!g_risk.Init(rcfg) || !g_orders.Init(GetPointer(g_risk), _Symbol, InpMagic, InpDeviation, InpMaxRetries))
   {
      LogError("OnInit", 0, "risk/order manager init failed");
      g_strategy.Deinit();
      delete g_strategy;
      g_strategy = NULL;
      LogClose();
      return INIT_FAILED;
   }
   g_orders.Reconcile();                 // adopt/check existing positions of this magic
   g_last_reconcile = TimeCurrent();
   IsNewBar(_Symbol, InpTimeframe);      // set the new-bar baseline

   if(!EventSetTimer(QC_TIMER_SECONDS))
   {
      LogError("OnInit", 0, "EventSetTimer failed");
      g_strategy.Deinit();
      delete g_strategy;
      g_strategy = NULL;
      LogClose();
      return INIT_FAILED;
   }

   g_last_health = HEALTH_BAD;
   g_ready = true;
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization                                           |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   g_ready = false;
   if(LogIsHealthy())
      LogEvent(EV_DEINIT, StringFormat("EA stop|reason=%d", reason));
   g_risk.SaveState();
   if(CheckPointer(g_strategy) == POINTER_DYNAMIC)
   {
      g_strategy.Deinit();
      delete g_strategy;
   }
   g_strategy = NULL;
   LogClose();
}

//+------------------------------------------------------------------+
//| Tick handler                                                      |
//+------------------------------------------------------------------+
void OnTick()
{
   if(!g_ready) return;

   // 1-3: kill switch, drawdown, daily loss, weekend
   if(!RunGuards()) return;

   // New bar is detected before the health gate so a bad tick cannot delay the decision to a later bar
   bool new_bar = IsNewBar(_Symbol, InpTimeframe);

   // 4: data health (fail closed)
   string health_reason;
   ENUM_HEALTH health = CheckDataHealth(_Symbol, InpTimeframe, g_health_cfg, health_reason);
   g_risk.SetHealth(health);
   if(health != g_last_health)
   {
      LogEvent(EV_DATA_HEALTH, StringFormat("from=%s|to=%s|reason=%s", HealthName(g_last_health), HealthName(health), health_reason));
      g_last_health = health;
   }
   if(health == HEALTH_BAD) return;

   // 5: strategy decides on closed bars only
   if(!new_bar) return;

   // 6: signal
   ulong           pos_ticket = 0;
   ENUM_SIGNAL_DIR pos_dir    = SIG_NONE;
   bool has_pos = g_orders.GetPosition(pos_ticket, pos_dir);

   SSignal s;
   ResetSignal(s);
   if(!g_strategy.OnNewBar(s, has_pos, pos_dir)) return;
   LogEvent(EV_SIGNAL, StringFormat("kind=%s|dir=%s|sl_dist=%.5f|tp_dist=%.5f|bar=%s|ref_price=%.5f|reason=%s",
            KindName(s.kind), DirName(s.dir), s.sl_distance, s.tp_distance,
            TimeToString(s.decision_time, TIME_DATE | TIME_MINUTES), s.decision_price, s.reason));

   // 7: exit
   if(s.kind == SIGK_EXIT)
   {
      if(has_pos)
         g_orders.ClosePosition(pos_ticket, "strategy exit: " + s.reason);
      return;
   }

   // 8: entry (blocked while the data is degraded)
   if(s.kind == SIGK_ENTRY)
   {
      if(health != HEALTH_OK)
      {
         LogEvent(EV_RISK_CHECK, "entry skipped: data health " + HealthName(health));
         return;
      }
      HandleEntry(s);
   }
}

//+------------------------------------------------------------------+
//| Timer handler (1 s watchdog, works without ticks)                 |
//+------------------------------------------------------------------+
void OnTimer()
{
   if(!g_ready) return;
   if(!RunGuards()) return;

   if(TimeCurrent() - g_last_reconcile >= (datetime)(InpReconcileMin * QC_SECONDS_PER_MIN))
   {
      g_orders.Reconcile();
      g_last_reconcile = TimeCurrent();
   }
   LogFlush();
}

//+------------------------------------------------------------------+
//| Trade transaction handler                                         |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(!g_ready) return;
   g_orders.OnTradeTransaction(trans, request, result);
}

//+------------------------------------------------------------------+
//| Tester pass finished: log one OPT_RUN event per parameter set     |
//| (used to count trials for Deflated Sharpe).                       |
//| Return: profit factor as the custom optimization criterion.       |
//+------------------------------------------------------------------+
double OnTester()
{
   double pf     = TesterStatistics(STAT_PROFIT_FACTOR);
   double profit = TesterStatistics(STAT_PROFIT);
   double dd     = TesterStatistics(STAT_EQUITYDD_PERCENT);
   double trades = TesterStatistics(STAT_TRADES);
   if(LogIsHealthy())
      LogEvent(EV_OPT_RUN, StringFormat("param_hash=%s|strategy_hash=%s|param_sets=%d|profit=%.2f|pf=%.3f|equity_dd_pct=%.2f|trades=%.0f",
               g_param_hash, (g_strategy != NULL ? g_strategy.ParamHash() : ""),
               InpParamSetCount, profit, pf, dd, trades));
   return pf;
}
