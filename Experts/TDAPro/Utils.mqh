//+------------------------------------------------------------------+
//| Utils.mqh - Helper functions | TDAPro EA | Version: 1.0.0         |
//+------------------------------------------------------------------+
#property strict

// ปัด lot ลงให้ตรง step ของโบรกเกอร์ (ไม่ปัดขึ้น เพื่อไม่ให้เสี่ยงเกินงบ)
double FloorVolume(const string sym, const double vol)
{
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(vol / step + 1e-9) * step;
   v = MathMin(vmax, v);
   int digits = (int)MathMax(0, MathRound(-MathLog10(step)));
   return NormalizeDouble(v, digits);
}

// อ่านค่า indicator buffer 1 ค่า (shift นับจากแท่งปัจจุบัน)
double BufValue(const int handle, const int shift)
{
   double b[1];
   if(handle == INVALID_HANDLE || CopyBuffer(handle, 0, shift, 1, b) != 1) return 0;
   return b[0];
}

// true เมื่อเปิดแท่งใหม่ของ TF นั้น (เรียกครั้งเดียวต่อ tick ต่อ TF)
bool IsNewBar(const string sym, const ENUM_TIMEFRAMES tf, datetime &last)
{
   datetime t = iTime(sym, tf, 0);
   if(t == 0 || t == last) return false;
   last = t;
   return true;
}
