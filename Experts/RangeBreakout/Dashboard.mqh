//+------------------------------------------------------------------+
//| Dashboard.mqh - แผงสถานะบนกราฟ                                          |
//+------------------------------------------------------------------+
#property strict

#define DASH_PREFIX    "RB_Dash_"
#define DASH_MAX_LINES 14

void DashCreate()
{
   DashDestroy();
   string bg = DASH_PREFIX + "bg";
   ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, bg, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, bg, OBJPROP_XDISTANCE, DashX);
   ObjectSetInteger(0, bg, OBJPROP_YDISTANCE, DashY);
   ObjectSetInteger(0, bg, OBJPROP_XSIZE, 380);
   ObjectSetInteger(0, bg, OBJPROP_YSIZE, DASH_MAX_LINES * 16 + 18);
   ObjectSetInteger(0, bg, OBJPROP_BGCOLOR, DashBgColor);
   ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   ObjectSetInteger(0, bg, OBJPROP_SELECTABLE, false);

   for(int i = 0; i < DASH_MAX_LINES; i++)
   {
      string name = DASH_PREFIX + "line" + IntegerToString(i);
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, DashX + 10);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, DashY + 8 + i * 16);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, DashFontSize);
      ObjectSetString(0, name, OBJPROP_TEXT, " ");
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   }
}

void DashDestroy()
{
   ObjectsDeleteAll(0, DASH_PREFIX);
}

void DashLine(int &index, const string text, const color clr)
{
   if(index >= DASH_MAX_LINES)
      return;
   string name = DASH_PREFIX + "line" + IntegerToString(index++);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
}

void DashUpdate(const datetime now)
{
   static datetime last = 0;
   if(!ShowDashboard || now == last || (MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_VISUAL_MODE)))
      return;
   last = now;

   Session s = SessionFor(now);
   int i = 0;

   DashLine(i, "RANGE BREAKOUT EA v" + EA_VERSION + "   " + _Symbol, DashTitleColor);
   DashLine(i, "Server time : " + TimeToString(now, TIME_DATE | TIME_MINUTES), clrSilver);
   DashLine(i, StringFormat("Balance : %.2f   Equity : %.2f", AccountInfoDouble(ACCOUNT_BALANCE),
                            AccountInfoDouble(ACCOUNT_EQUITY)), DashTextColor);
   DashLine(i, StringFormat("Range %02d:%02d-%02d:%02d   Trade end %02d:%02d", RangeStartHour, RangeStartMin,
                            RangeEndHour, RangeEndMin, TradingEndHour, TradingEndMin), DashTextColor);

   if(g_range.ready && g_range.session == s.start)
   {
      DashLine(i, StringFormat("High : %.*f   Low : %.*f", _Digits, g_range.high, _Digits, g_range.low), DashTextColor);
      DashLine(i, StringFormat("Range size : %.0f pts", (g_range.high - g_range.low) / _Point), DashTextColor);
      for(int dir = 1; dir >= -1; dir -= 2)
      {
         double entry = SymbolInfoDouble(_Symbol, (dir > 0) ? SYMBOL_ASK : SYMBOL_BID);
         double sl, tp;
         BuildLevels(dir, entry, sl, tp);
         double lots = CalcLotSize((dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, entry, sl, false);
         double risk = LossAtStop((dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, lots, entry, sl);
         DashLine(i, StringFormat("%s SL %.*f TP %.*f", (dir > 0 ? "Buy " : "Sell"), _Digits, sl, _Digits, tp),
                  (dir > 0 ? clrLime : clrOrangeRed));
         DashLine(i, StringFormat("     lot %.2f  risk %.2f", lots, risk), DashTextColor);
      }
   }
   else
      DashLine(i, "Range : no data", clrSilver);

   string st = "ENABLED (waiting breakout)";
   if(g_halted)                  st = "HALTED (max drawdown)";
   else if(HasOwnPosition())     st = "IN POSITION";
   else if(now >= s.tradeEnd)    st = "CLOSED (past trading end)";
   else if(now < s.rangeEnd)     st = "WAITING (range forming)";
   else if(TradedSince(s.start)) st = "DONE (traded this session)";
   DashLine(i, "Trading : " + st, g_halted ? clrOrangeRed : clrAqua);

   DashLine(i, StringFormat("Spread : %d pts   Peak DD limit : %.1f%%",
                            (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD), MaxDrawdownPercent), DashTextColor);

   while(i < DASH_MAX_LINES)
      DashLine(i, " ", DashTextColor);
   ChartRedraw(0);
}
