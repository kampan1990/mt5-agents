//+------------------------------------------------------------------+
//| Strategy.mqh - กรอบราคา, สัญญาณเบรก, ระดับ SL/TP                        |
//+------------------------------------------------------------------+
#property strict

#define BOX_PREFIX "RB_Box_"

struct RangeData
{
   datetime session;
   double   high;
   double   low;
   bool     ready;     // มีค่า high/low แล้ว
   bool     final;     // จบกรอบแล้ว ค่าไม่เปลี่ยนอีก
};

RangeData g_range;
datetime  g_lastSignalBar = 0;

void StrategyInit()
{
   ZeroMemory(g_range);
   g_lastSignalBar = iTime(_Symbol, BreakoutTF, 0);
}

void DrawRange(const Session &s)
{
   string name = BOX_PREFIX + TimeToString(s.start, TIME_DATE);
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_RECTANGLE, 0, s.start, g_range.low, s.rangeEnd, g_range.high);
      ObjectSetInteger(0, name, OBJPROP_FILL, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrYellow);
   }
   else
   {
      ObjectMove(0, name, 0, s.start, g_range.low);
      ObjectMove(0, name, 1, s.rangeEnd, g_range.high);
   }
}

void UpdateRange(const Session &s, const datetime now)
{
   if(g_range.session != s.start)
   {
      ZeroMemory(g_range);
      g_range.session = s.start;
   }
   if(g_range.final)
      return;

   // ไม่รวมแท่ง M1 ที่เปิดตรงเวลาจบกรอบ
   datetime to = (now < s.rangeEnd) ? now : s.rangeEnd - 1;
   MqlRates rates[];
   int n = CopyRates(_Symbol, PERIOD_M1, s.start, to, rates);
   if(n <= 0)
      return;

   double hi = rates[0].high;
   double lo = rates[0].low;
   for(int i = 1; i < n; i++)
   {
      hi = MathMax(hi, rates[i].high);
      lo = MathMin(lo, rates[i].low);
   }
   g_range.high  = hi;
   g_range.low   = lo;
   g_range.ready = true;
   g_range.final = (now >= s.rangeEnd && SeriesInfoInteger(_Symbol, PERIOD_M1, SERIES_SYNCHRONIZED) != 0);
   DrawRange(s);
}

bool IsNewSignalBar()
{
   datetime bar = iTime(_Symbol, BreakoutTF, 0);
   if(bar == 0 || bar == g_lastSignalBar)
      return false;
   bool first = (g_lastSignalBar == 0);
   g_lastSignalBar = bar;
   return !first;
}

// +1 = Buy, -1 = Sell, 0 = ไม่มีสัญญาณ
int GetSignal(const Session &s)
{
   datetime barTime = iTime(_Symbol, BreakoutTF, 1);
   if(barTime < s.start || barTime + PeriodSeconds(BreakoutTF) <= s.rangeEnd)
      return 0;
   if(SkipFirstBarAfterRange && barTime == s.rangeEnd)
      return 0;

   double c = iClose(_Symbol, BreakoutTF, 1);
   if(c > g_range.high)
      return 1;
   if(c > 0 && c < g_range.low)
      return -1;
   return 0;
}

void BuildLevels(const int dir, const double entry, double &sl, double &tp)
{
   double size = g_range.high - g_range.low;
   if(dir > 0)
   {
      sl = RoundToTick(g_range.low);
      tp = RoundToTick(TPMode == TP_RR ? entry + (entry - sl) * RewardRatio : g_range.high + size);
   }
   else
   {
      sl = RoundToTick(g_range.high);
      tp = RoundToTick(TPMode == TP_RR ? entry - (sl - entry) * RewardRatio : g_range.low - size);
   }
}

bool LevelsValid(const int dir, const double sl, const double tp)
{
   double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double stops = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;

   if(sl <= 0 || tp <= 0)
      return false;
   if(dir > 0)
      return (sl < bid && bid - sl >= stops && tp > ask && tp - bid >= stops);
   return (sl > ask && sl - ask >= stops && tp < bid && ask - tp >= stops);
}
