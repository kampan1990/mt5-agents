//+------------------------------------------------------------------+
//| Utils.mqh - Helper functions | EMA3M1 EA | Version: 1.0.0         |
//+------------------------------------------------------------------+
#property strict

// ปัดขนาด lot ลงให้ตรง step/min/max ของโบรกเกอร์
double NormalizeVolume(const string sym, double vol)
{
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   vol = MathFloor(vol / step + 1e-9) * step;
   vol = MathMax(vmin, MathMin(vmax, vol));
   int digits = (int)MathMax(0, MathRound(-MathLog10(step)));
   return NormalizeDouble(vol, digits);
}

// ปัดราคาให้ตรง tick size
double NormalizePrice(const string sym, const double price)
{
   double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   int    d  = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(ts <= 0) return NormalizeDouble(price, d);
   return NormalizeDouble(MathRound(price / ts) * ts, d);
}

// ระยะขั้นต่ำของ SL/TP จากราคาปัจจุบัน (หน่วยราคา) = max(stops level, freeze level)
double MinStopDistance(const string sym)
{
   double pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   long   sl = SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL);
   long   fl = SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL);
   return (double)MathMax(sl, fl) * pt;
}
