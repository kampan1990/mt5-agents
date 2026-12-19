//+------------------------------------------------------------------+
//| Utils.mqh                                                         |
//| QuantCore EA - helpers, data health, session, position queries    |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//+------------------------------------------------------------------+
#ifndef QC_UTILS_MQH
#define QC_UTILS_MQH

#include "Types.mqh"

const int    QC_RANGE_BARS       = 14;          // closed bars used for the jump-filter range
const int    QC_MAX_STEP_DIGITS  = 8;           // max decimals probed for volume step
const uint   QC_FNV_OFFSET       = 2166136261;  // FNV-1a 32-bit offset basis
const uint   QC_FNV_PRIME        = 16777619;    // FNV-1a 32-bit prime
const int    QC_FRIDAY           = 5;
const int    QC_SATURDAY         = 6;
const int    QC_SUNDAY           = 0;

//+------------------------------------------------------------------+
//| Number of decimals of a volume step (0.01 -> 2).                  |
//| Params: step - volume step. Return: decimals.                     |
//+------------------------------------------------------------------+
int StepDigits(const double step)
{
   double scale = 1.0;
   for(int d = 0; d <= QC_MAX_STEP_DIGITS; d++)
   {
      double scaled = step * scale;
      if(MathAbs(scaled - MathRound(scaled)) < 1e-7)
         return d;
      scale *= 10.0;
   }
   return QC_MAX_STEP_DIGITS;
}

//+------------------------------------------------------------------+
//| Round a volume DOWN to broker step and clamp to max.              |
//| Params: sym - symbol; vol - raw volume.                           |
//| Return: valid volume, or 0.0 if below the broker minimum (never   |
//|         rounds up past the requested risk).                       |
//+------------------------------------------------------------------+
double NormalizeVolume(const string sym, const double vol)
{
   double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(vmin <= 0.0 || vmax <= 0.0 || step <= 0.0 || vol <= 0.0)
      return 0.0;
   double v = MathMin(vol, vmax);
   v = MathFloor(v / step + QC_EPS) * step;
   v = NormalizeDouble(v, StepDigits(step));
   if(v < vmin - QC_EPS)
      return 0.0;
   return v;
}

//+------------------------------------------------------------------+
//| Normalize a price to tick size and digits.                        |
//| Params: sym - symbol; p - price. Return: normalized price.        |
//+------------------------------------------------------------------+
double NormalizePrice(const string sym, const double p)
{
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double tick   = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   double v = p;
   if(tick > 0.0)
      v = MathRound(p / tick) * tick;
   return NormalizeDouble(v, digits);
}

//+------------------------------------------------------------------+
//| Convert points to price distance.                                 |
//| Params: sym - symbol; pts - points. Return: price distance.       |
//+------------------------------------------------------------------+
double PointsToPrice(const string sym, const double pts)
{
   return pts * SymbolInfoDouble(sym, SYMBOL_POINT);
}

//+------------------------------------------------------------------+
//| Order filling mode supported by the symbol (FOK > IOC > RETURN).  |
//| Params: sym - symbol. Return: filling type.                       |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING GetFillingMode(const string sym)
{
   long fm = SymbolInfoInteger(sym, SYMBOL_FILLING_MODE);
   if((fm & SYMBOL_FILLING_FOK) != 0) return ORDER_FILLING_FOK;
   if((fm & SYMBOL_FILLING_IOC) != 0) return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
}

//+------------------------------------------------------------------+
//| Count open positions of this EA.                                  |
//| Params: magic - magic number; symbol - "" means any symbol.       |
//| Return: count.                                                    |
//+------------------------------------------------------------------+
int CountPositions(const long magic, const string symbol)
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != magic) continue;
      if(symbol != "" && PositionGetString(POSITION_SYMBOL) != symbol) continue;
      count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| Sum volume of open positions of this EA.                          |
//| Params: magic - magic number; symbol - "" means any symbol.       |
//| Return: total lots.                                               |
//+------------------------------------------------------------------+
double SumPositionLots(const long magic, const string symbol)
{
   double lots = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != magic) continue;
      if(symbol != "" && PositionGetString(POSITION_SYMBOL) != symbol) continue;
      lots += PositionGetDouble(POSITION_VOLUME);
   }
   return lots;
}

//+------------------------------------------------------------------+
//| Check market data health. Fail closed: any missing data is not OK.|
//| Params: sym, tf - instrument; cfg - thresholds; reason - output   |
//|         text. Return: HEALTH_OK / DEGRADED (entries blocked) /    |
//|         BAD (nothing evaluated).                                  |
//| Note: keeps per-process state for the jump filter (single symbol).|
//+------------------------------------------------------------------+
ENUM_HEALTH CheckDataHealth(const string sym, const ENUM_TIMEFRAMES tf,
                            const SHealthCfg &cfg, string &reason)
{
   static double   s_last_mid   = 0.0;
   static datetime s_range_bar  = 0;
   static double   s_avg_range  = 0.0;

   reason = "";

   if(SymbolInfoInteger(sym, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
   {
      reason = "symbol trade mode is not FULL";
      return HEALTH_BAD;
   }

   MqlTick tk;
   if(!SymbolInfoTick(sym, tk))
   {
      reason = StringFormat("SymbolInfoTick failed err=%d", GetLastError());
      return HEALTH_BAD;
   }
   if(tk.bid <= 0.0 || tk.ask <= 0.0 || tk.ask < tk.bid)
   {
      reason = StringFormat("invalid quote bid=%.5f ask=%.5f", tk.bid, tk.ask);
      return HEALTH_BAD;
   }

   long age = (long)(TimeTradeServer() - tk.time);
   if(age > cfg.max_tick_age_sec)
   {
      reason = StringFormat("tick age %d s > %d", (int)age, cfg.max_tick_age_sec);
      return HEALTH_BAD;
   }

   double point = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(point <= 0.0)
   {
      reason = "point size invalid";
      return HEALTH_BAD;
   }
   double spread_pts = (tk.ask - tk.bid) / point;
   if(spread_pts > cfg.max_spread_points)
   {
      reason = StringFormat("spread %.1f pts > %.1f", spread_pts, cfg.max_spread_points);
      return HEALTH_BAD;
   }

   // Refresh the average closed-bar range once per bar (jump-filter scale)
   datetime bar0 = iTime(sym, tf, 0);
   if(bar0 == 0)
   {
      reason = "bar time unavailable";
      return HEALTH_DEGRADED;
   }
   if(bar0 != s_range_bar)
   {
      double hi[], lo[];
      if(CopyHigh(sym, tf, 1, QC_RANGE_BARS, hi) != QC_RANGE_BARS ||
         CopyLow(sym, tf, 1, QC_RANGE_BARS, lo)  != QC_RANGE_BARS)
      {
         reason = "history bars unavailable";
         return HEALTH_DEGRADED;
      }
      double sum = 0.0;
      for(int i = 0; i < QC_RANGE_BARS; i++)
         sum += (hi[i] - lo[i]);
      s_avg_range = sum / QC_RANGE_BARS;
      s_range_bar = bar0;
   }
   if(s_avg_range <= 0.0)
   {
      reason = "average bar range is zero";
      return HEALTH_DEGRADED;
   }

   // Jump filter: one-tick move larger than k x average range
   double mid = (tk.ask + tk.bid) * 0.5;
   bool   jump = (s_last_mid > 0.0 && cfg.max_jump_atr > 0.0 &&
                  MathAbs(mid - s_last_mid) > cfg.max_jump_atr * s_avg_range);
   s_last_mid = mid;
   if(jump)
   {
      reason = StringFormat("price jump > %.1f x range(%.5f)", cfg.max_jump_atr, s_avg_range);
      return HEALTH_DEGRADED;
   }
   return HEALTH_OK;
}

//+------------------------------------------------------------------+
//| Is a new entry allowed at this server time (session + weekdays)?  |
//| Params: t - server time; cfg - session config.                    |
//| Return: true if inside session and before the Friday cut.         |
//+------------------------------------------------------------------+
bool IsTradingSession(const datetime t, const SSessionCfg &cfg)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   if(dt.day_of_week == QC_SATURDAY || dt.day_of_week == QC_SUNDAY)
      return false;
   if(dt.day_of_week == QC_FRIDAY && dt.hour >= cfg.friday_cut_hour)
      return false;
   if(cfg.start_hour <= cfg.end_hour)
      return (dt.hour >= cfg.start_hour && dt.hour < cfg.end_hour);
   return (dt.hour >= cfg.start_hour || dt.hour < cfg.end_hour);   // session wraps midnight
}

//+------------------------------------------------------------------+
//| Must open positions be flattened before the weekend?              |
//| Params: t - server time; cfg - session config.                    |
//| Return: true from Friday flat hour onward (and on weekend days).  |
//+------------------------------------------------------------------+
bool IsWeekendFlatTime(const datetime t, const SSessionCfg &cfg)
{
   if(!cfg.close_before_weekend)
      return false;
   MqlDateTime dt;
   TimeToStruct(t, dt);
   if(dt.day_of_week == QC_SATURDAY || dt.day_of_week == QC_SUNDAY)
      return true;
   return (dt.day_of_week == QC_FRIDAY && dt.hour >= cfg.friday_flat_hour);
}

//+------------------------------------------------------------------+
//| News blackout from fixed daily times in an input string.          |
//| Params: t - server time; cfg - session config.                    |
//| Return: true if inside +-blackout minutes of any listed time.     |
//|         Unparsable list => true (fail closed). Off => false.      |
//+------------------------------------------------------------------+
bool IsNewsBlackout(const datetime t, const SSessionCfg &cfg)
{
   if(!cfg.use_news_filter)
      return false;
   string items[];
   int n = StringSplit(cfg.news_times, ',', items);
   if(n <= 0)
      return false;   // filter on but empty list: nothing to block
   MqlDateTime dt;
   TimeToStruct(t, dt);
   int now_min = dt.hour * QC_MINUTES_PER_HOUR + dt.min;
   for(int i = 0; i < n; i++)
   {
      string hm[];
      StringTrimLeft(items[i]);
      StringTrimRight(items[i]);
      if(StringSplit(items[i], ':', hm) != 2)
         return true;
      int ev_min = (int)StringToInteger(hm[0]) * QC_MINUTES_PER_HOUR + (int)StringToInteger(hm[1]);
      if(MathAbs(now_min - ev_min) <= cfg.news_blackout_min)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Detect a newly opened bar. The first call only sets the baseline  |
//| and returns false. Params: sym, tf. Return: true on a new bar.    |
//| Note: single symbol/timeframe state (static).                     |
//+------------------------------------------------------------------+
bool IsNewBar(const string sym, const ENUM_TIMEFRAMES tf)
{
   static datetime s_last_bar = 0;
   datetime cur = iTime(sym, tf, 0);
   if(cur == 0)
      return false;
   if(s_last_bar == 0)
   {
      s_last_bar = cur;
      return false;
   }
   if(cur != s_last_bar)
   {
      s_last_bar = cur;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| FNV-1a 32-bit hash of a string, as 8 hex chars (parameter hash).  |
//| Params: s - text. Return: hex hash.                               |
//+------------------------------------------------------------------+
string HashString(const string s)
{
   uint h = QC_FNV_OFFSET;
   int  n = StringLen(s);
   for(int i = 0; i < n; i++)
   {
      h ^= (uint)StringGetCharacter(s, i);
      h *= QC_FNV_PRIME;
   }
   return StringFormat("%08X", h);
}

#endif // QC_UTILS_MQH
