//+------------------------------------------------------------------+
//| Types.mqh                                                         |
//| QuantCore EA - shared enums, structs and constants                |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//+------------------------------------------------------------------+
#ifndef QC_TYPES_MQH
#define QC_TYPES_MQH

//--- Version string written to every log line (rule/parameter version)
const string QC_RULE_VERSION = "QC-1.0.0";

//--- Generic numeric constants (no magic numbers elsewhere)
const double QC_EPS              = 1e-9;     // floating point tolerance
const double QC_PERCENT          = 100.0;    // percent scale
const int    QC_SECONDS_PER_MIN  = 60;
const int    QC_MINUTES_PER_HOUR = 60;
const int    QC_SECONDS_PER_DAY  = 86400;
const double QC_NO_LIMIT         = DBL_MAX;  // "no cap" marker for lot caps

//--- Signal direction (value doubles as sign multiplier)
enum ENUM_SIGNAL_DIR
{
   SIG_NONE  = 0,
   SIG_LONG  = 1,
   SIG_SHORT = -1
};

//--- Signal kind
enum ENUM_SIGNAL_KIND
{
   SIGK_ENTRY,
   SIGK_EXIT,
   SIGK_HOLD
};

//--- Pre-trade verdict. STALE = fail closed (missing/old/invalid data)
enum ENUM_RISK_VERDICT
{
   RISK_ALLOW,
   RISK_BLOCK_HARD,
   RISK_BLOCK_SOFT,
   RISK_BLOCK_STALE
};

//--- Data health
enum ENUM_HEALTH
{
   HEALTH_OK,
   HEALTH_DEGRADED,   // blocks new entries, exits still evaluated
   HEALTH_BAD         // nothing evaluated, fail closed
};

//--- Order lifecycle (named ENUM_QC_ORDER_STATE: ENUM_ORDER_STATE is built into MQL5)
enum ENUM_QC_ORDER_STATE
{
   OS_NEW,
   OS_SENT,
   OS_ACK,
   OS_PARTIAL,
   OS_FILLED,
   OS_CANCELED,
   OS_REJECTED,
   OS_EXPIRED
};

//--- Strategy selector for the factory
enum ENUM_STRATEGY_ID
{
   STRAT_DONCHIAN     = 0,   // Donchian Trend (baseline)
   STRAT_TRENDLINE_MTF = 1   // Trendline MTF (H1 trend, M15 zone, M5 trigger; run on M5)
};

//--- Trendline MTF mode selector
enum ENUM_TL_MODE
{
   TLM_BOUNCE = 0,        // Mode 1: bounce off trendline with the trend
   TLM_BREAK_RETEST = 1,  // Mode 2: trendline + swing break, then retest
   TLM_BOTH = 2           // Both modes (bounce evaluated first)
};

//--- Log event types
enum ENUM_EVENT_TYPE
{
   EV_INIT,
   EV_PARAMS,
   EV_DATA_HEALTH,
   EV_SIGNAL,
   EV_RISK_CHECK,
   EV_ORDER_STATE,
   EV_FILL,
   EV_POSITION_CLOSE,
   EV_RECONCILE,
   EV_KILL,
   EV_OVERRIDE,
   EV_DEINIT,
   EV_OPT_RUN,
   EV_ERROR,
   EV_CORRECTION
};

//--- Output of a Strategy. Strategies never send orders, they only return this.
struct SSignal
{
   ENUM_SIGNAL_KIND kind;
   ENUM_SIGNAL_DIR  dir;
   double           sl_distance;     // price units, must be > 0 for ENTRY
   double           tp_distance;     // price units, must be > 0 for ENTRY
   double           edge_mu;         // expected return per trade in R multiples, 0 = unknown
   double           edge_sigma;      // std dev of edge in R multiples, 0 = unknown
   datetime         decision_time;   // open time of the closed bar used for the decision
   double           decision_price;  // reference price for implementation shortfall
   string           reason;          // short text for the log
};

//--- Order intent built by the EA, validated by RiskManager, sent by OrderManager
struct SOrderIntent
{
   ENUM_SIGNAL_DIR dir;
   double          lots;
   double          sl;               // absolute price
   double          tp;               // absolute price
   ulong           magic;
   string          comment;
   SSignal         sig;
};

//--- Risk snapshot
struct SRiskSnapshot
{
   double   equity;
   double   balance;
   double   peak_equity;
   double   dd_pct;
   double   tuw_bars;
   double   daily_pnl;
   double   daily_loss_pct;
   double   es_est;
   double   exposure_lots;
   datetime asof;
   ulong    tick_ms;     // GetTickCount64() when the snapshot was taken (age check)
   bool     valid;
};

//--- Risk configuration (filled from EA inputs)
struct SRiskConfig
{
   string          symbol;
   ENUM_TIMEFRAMES tf;
   long            magic;
   double          risk_percent;
   double          max_dd_pct;
   double          soft_dd_pct;
   double          daily_loss_pct;
   int             max_trades;
   int             max_consec_losses;
   int             cooldown_bars;
   double          kelly_fraction;
   double          max_lot;
   double          max_exposure_lots;
   double          min_margin_level;
   int             max_tuw_bars;
   double          es_confidence;
   double          es_limit_pct;
   int             es_min_trades;
   int             max_risk_age_sec;
   double          max_spread_points;
   bool            emergency_stop;
   bool            soft_override;
};

//--- Data health configuration
struct SHealthCfg
{
   double max_spread_points;
   int    max_tick_age_sec;
   double max_jump_atr;
};

//--- Session configuration
struct SSessionCfg
{
   int    start_hour;
   int    end_hour;
   int    friday_cut_hour;
   int    friday_flat_hour;
   bool   close_before_weekend;
   bool   use_news_filter;
   int    news_blackout_min;
   string news_times;        // daily event times "HH:MM,HH:MM" (server time)
};

//--- Strategy configuration (Donchian baseline)
struct SStrategyCfg
{
   int    n_entry;
   int    n_exit;
   int    atr_period;
   double sl_atr;
   double tp_atr;
   double atr_min_pts;       // 0 = filter disabled
   double atr_max_pts;       // 0 = filter disabled
   bool   allow_short;
   int    param_set_count;
};

//--- Strategy configuration (Trendline MTF)
struct STrendlineCfg
{
   ENUM_TL_MODE mode;
   int    swing_n;           // fractal bars each side (H1 and M15 swings)
   int    minor_n;           // fractal bars each side (M5 minor swings)
   int    atr_period;        // ATR period on M15
   double tol_atr;           // line/break tolerance in ATR
   double zone_atr;          // max distance of the pullback/retest to the line/zone in ATR
   double max_entry_atr;     // max distance of the entry close to the line/zone in ATR
   double confluence_relax;  // multiplier on zone_atr/max_entry_atr when an old S-R level coincides (1 = off)
   double sl_buf_atr;        // SL buffer beyond the swing in ATR
   double min_rr;            // minimum reward/risk
   double fallback_rr;       // RR used when no next S-R level exists
   int    pullback_bars;     // M5 bars scanned for the pullback
   int    break_max_bars;    // max age of the M15 break in M15 bars (mode 2)
   bool   allow_short;
   int    param_set_count;
};

//+------------------------------------------------------------------+
//| Reset a signal to a neutral state.                                |
//| Params: s - signal to reset. Return: none.                        |
//+------------------------------------------------------------------+
void ResetSignal(SSignal &s)
{
   s.kind           = SIGK_HOLD;
   s.dir            = SIG_NONE;
   s.sl_distance    = 0.0;
   s.tp_distance    = 0.0;
   s.edge_mu        = 0.0;
   s.edge_sigma     = 0.0;
   s.decision_time  = 0;
   s.decision_price = 0.0;
   s.reason         = "";
}

//+------------------------------------------------------------------+
//| Reset an order intent. Params: it - intent. Return: none.         |
//+------------------------------------------------------------------+
void ResetIntent(SOrderIntent &it)
{
   it.dir     = SIG_NONE;
   it.lots    = 0.0;
   it.sl      = 0.0;
   it.tp      = 0.0;
   it.magic   = 0;
   it.comment = "";
   ResetSignal(it.sig);
}

//+------------------------------------------------------------------+
//| Name helpers for logging. Return: short text.                     |
//+------------------------------------------------------------------+
string DirName(const ENUM_SIGNAL_DIR d)
{
   if(d == SIG_LONG)  return "LONG";
   if(d == SIG_SHORT) return "SHORT";
   return "NONE";
}

string KindName(const ENUM_SIGNAL_KIND k)
{
   if(k == SIGK_ENTRY) return "ENTRY";
   if(k == SIGK_EXIT)  return "EXIT";
   return "HOLD";
}

string VerdictName(const ENUM_RISK_VERDICT v)
{
   switch(v)
   {
      case RISK_ALLOW:       return "ALLOW";
      case RISK_BLOCK_HARD:  return "BLOCK_HARD";
      case RISK_BLOCK_SOFT:  return "BLOCK_SOFT";
      case RISK_BLOCK_STALE: return "BLOCK_STALE";
   }
   return "UNKNOWN";
}

string HealthName(const ENUM_HEALTH h)
{
   switch(h)
   {
      case HEALTH_OK:       return "OK";
      case HEALTH_DEGRADED: return "DEGRADED";
      case HEALTH_BAD:      return "BAD";
   }
   return "UNKNOWN";
}

string OrderStateName(const ENUM_QC_ORDER_STATE s)
{
   switch(s)
   {
      case OS_NEW:      return "NEW";
      case OS_SENT:     return "SENT";
      case OS_ACK:      return "ACK";
      case OS_PARTIAL:  return "PARTIAL";
      case OS_FILLED:   return "FILLED";
      case OS_CANCELED: return "CANCELED";
      case OS_REJECTED: return "REJECTED";
      case OS_EXPIRED:  return "EXPIRED";
   }
   return "UNKNOWN";
}

string EventName(const ENUM_EVENT_TYPE e)
{
   switch(e)
   {
      case EV_INIT:           return "INIT";
      case EV_PARAMS:         return "PARAMS";
      case EV_DATA_HEALTH:    return "DATA_HEALTH";
      case EV_SIGNAL:         return "SIGNAL";
      case EV_RISK_CHECK:     return "RISK_CHECK";
      case EV_ORDER_STATE:    return "ORDER_STATE";
      case EV_FILL:           return "FILL";
      case EV_POSITION_CLOSE: return "POSITION_CLOSE";
      case EV_RECONCILE:      return "RECONCILE";
      case EV_KILL:           return "KILL";
      case EV_OVERRIDE:       return "OVERRIDE";
      case EV_DEINIT:         return "DEINIT";
      case EV_OPT_RUN:        return "OPT_RUN";
      case EV_ERROR:          return "ERROR";
      case EV_CORRECTION:     return "CORRECTION";
   }
   return "UNKNOWN";
}

#endif // QC_TYPES_MQH
