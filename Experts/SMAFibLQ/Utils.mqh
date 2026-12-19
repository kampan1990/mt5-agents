//+------------------------------------------------------------------+
//| Utils.mqh                                                         |
//| SMAFibLQ EA - Helper functions                                    |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict

// ปัด lot ให้ตรง step/min/max ของโบรกเกอร์ (ปัดลงเสมอ)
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

// ระยะขั้นต่ำของ SL/TP จากราคา (stops level + freeze level)
double MinStopDistance(const string sym)
{
   double pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   long lv = MathMax(SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL),
                     SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL));
   return (double)lv * pt;
}

// อ่านค่า indicator buffer 2 แท่งที่ปิดแล้ว: v1 = shift 1, v2 = shift 2
bool Read2(const int handle, double &v1, double &v2)
{
   double b[];
   ArraySetAsSeries(b, true);
   if(handle == INVALID_HANDLE) return false;
   if(CopyBuffer(handle, 0, 1, 2, b) != 2) return false;
   v1 = b[0];
   v2 = b[1];
   return (v1 > 0 && v2 > 0);
}
