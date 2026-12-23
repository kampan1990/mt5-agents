//+------------------------------------------------------------------+
//| Utils.mqh - เวลา, ราคา, lot, ตรวจ input                              |
//+------------------------------------------------------------------+
#property strict

struct Session
{
   datetime start;      // เริ่มกรอบ
   datetime rangeEnd;   // จบกรอบ
   datetime tradeEnd;   // หมดเวลาเทรด
};

// นาทีจาก RangeStart ไปถึงเวลาที่กำหนด (รองรับข้ามเที่ยงคืน)
int MinutesFromStart(const int hour, const int minute)
{
   return (hour * 60 + minute - (RangeStartHour * 60 + RangeStartMin) + 1440) % 1440;
}

// รอบล่าสุดที่เริ่มก่อนหรือเท่ากับเวลา t
Session SessionFor(const datetime t)
{
   Session s;
   datetime day = t - (t % 86400);
   s.start = day + (RangeStartHour * 60 + RangeStartMin) * 60;
   if(t < s.start)
      s.start -= 86400;
   s.rangeEnd = s.start + MinutesFromStart(RangeEndHour, RangeEndMin) * 60;
   s.tradeEnd = s.start + MinutesFromStart(TradingEndHour, TradingEndMin) * 60;
   return s;
}

bool ValidTime(const int hour, const int minute)
{
   return (hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59);
}

bool ValidateInputs()
{
   bool ok = ValidTime(RangeStartHour, RangeStartMin) &&
             ValidTime(RangeEndHour, RangeEndMin) &&
             ValidTime(TradingEndHour, TradingEndMin);
   if(ok)
   {
      int rangeLen = MinutesFromStart(RangeEndHour, RangeEndMin);
      int tradeLen = MinutesFromStart(TradingEndHour, TradingEndMin);
      ok = (rangeLen > 0 && tradeLen > rangeLen);
   }
   if(ok)
      ok = (RiskPercent > 0 && RiskPercent <= 100 && FixedLot > 0 && RewardRatio > 0 &&
            MaxDrawdownPercent >= 0 && MaxDrawdownPercent < 100 &&
            DeviationPoints >= 0 && MagicNumber > 0);
   if(!ok)
      Print("[RB] Invalid inputs: check session times, risk, ratio, drawdown, magic");
   return ok;
}

double RoundToTick(const double price)
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0)
      return NormalizeDouble(price, _Digits);
   return NormalizeDouble(MathRound(price / tick) * tick, _Digits);
}

// ปัดลงตาม step คืน 0 เมื่อต่ำกว่า min lot (ไม่ปัดขึ้น)
double FloorLot(double lots)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0)
      step = 0.01;
   lots = MathFloor(lots / step + 1e-8) * step;
   lots = MathMin(lots, vmax);
   if(lots < vmin - 1e-8)
      return 0;
   return NormalizeDouble(lots, (int)MathMax(0, MathCeil(-MathLog10(step) - 1e-8)));
}

void SetChartColors()
{
   ChartSetInteger(0, CHART_COLOR_BACKGROUND, clrBlack);
   ChartSetInteger(0, CHART_SHOW_GRID, false);
   ChartSetInteger(0, CHART_COLOR_CANDLE_BULL, clrGreen);
   ChartSetInteger(0, CHART_COLOR_CANDLE_BEAR, clrRed);
   ChartSetInteger(0, CHART_COLOR_CHART_UP, clrGreen);
   ChartSetInteger(0, CHART_COLOR_CHART_DOWN, clrRed);
   ChartSetInteger(0, CHART_COLOR_FOREGROUND, clrWhite);
}
