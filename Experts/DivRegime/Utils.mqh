//+------------------------------------------------------------------+
//| Utils.mqh                                                         |
//| DivRegime EA - Helper functions                                   |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict
#ifndef DIVREGIME_UTILS_MQH
#define DIVREGIME_UTILS_MQH

//--- true เมื่อเกิดแท่งใหม่ (เรียกครั้งเดียวต่อ tick) | in: symbol, tf, lastBar(ref)
bool IsNewBar(const string sym, const ENUM_TIMEFRAMES tf, datetime &lastBar)
{
   datetime t = iTime(sym, tf, 0);
   if(t == 0) return false;
   if(t == lastBar) return false;
   lastBar = t;
   return true;
}

//--- Spread เป็น points | return: spread ปัจจุบัน
double SpreadPoints(const string sym)
{
   double pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt <= 0) return 1e9;
   return (SymbolInfoDouble(sym, SYMBOL_ASK) - SymbolInfoDouble(sym, SYMBOL_BID)) / pt;
}

//--- ปัด lot ลงตาม volume step และอยู่ในช่วง min/max | return: 0 ถ้าต่ำกว่า min
double NormalizeVolumeDown(const string sym, const double lot)
{
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   if(step <= 0) return 0;
   double v = MathFloor(lot / step + 1e-9) * step;
   if(v < vmin) return 0;
   if(v > vmax) v = vmax;
   int digits = (int)MathMax(0, MathRound(-MathLog10(step)));
   return NormalizeDouble(v, digits);
}

//--- Normalize ราคาตาม digits ของ symbol
double NormPrice(const string sym, const double price)
{
   return NormalizeDouble(price, (int)SymbolInfoInteger(sym, SYMBOL_DIGITS));
}

#endif
