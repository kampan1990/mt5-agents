//+------------------------------------------------------------------+
//| RiskManager.mqh - drawdown, lot, margin, filter, กันเทรดซ้ำ              |
//+------------------------------------------------------------------+
#property strict

bool   g_halted = false;
double g_peakEquity = 0;

string GvName(const string key)
{
   return StringFormat("RB.%I64d.%I64d.%s.%s", AccountInfoInteger(ACCOUNT_LOGIN), MagicNumber, _Symbol, key);
}

// เก็บใน Global Variables ของ terminal จึงไม่หายเมื่อรีสตาร์ท
void RiskInit()
{
   if(ResetDrawdownGuard)
   {
      GlobalVariableDel(GvName("peak"));
      GlobalVariableDel(GvName("halt"));
      Log("Drawdown guard reset - set ResetDrawdownGuard back to false");
   }
   g_peakEquity = GlobalVariableCheck(GvName("peak")) ? GlobalVariableGet(GvName("peak"))
                                                      : AccountInfoDouble(ACCOUNT_EQUITY);
   g_halted = (MaxDrawdownPercent > 0 && GlobalVariableCheck(GvName("halt")));
   if(g_halted)
      Log("Trading is HALTED by max drawdown (use ResetDrawdownGuard to resume)");
}

void RiskUpdateDrawdown()
{
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(MaxDrawdownPercent <= 0 || g_halted || equity <= 0)
      return;

   if(equity > g_peakEquity || !GlobalVariableCheck(GvName("peak")))
   {
      g_peakEquity = MathMax(equity, g_peakEquity);
      GlobalVariableSet(GvName("peak"), g_peakEquity);
   }
   double dd = (g_peakEquity - equity) / g_peakEquity * 100.0;
   if(dd >= MaxDrawdownPercent)
   {
      g_halted = true;
      GlobalVariableSet(GvName("halt"), 1);
      GlobalVariablesFlush();
      Log(StringFormat("Max drawdown %.2f%% reached - trading halted", dd));
   }
}

// ใช้กับตำแหน่งที่ถูกเลือกด้วย PositionGetTicket() แล้ว
bool IsOwnPosition()
{
   return (PositionGetString(POSITION_SYMBOL) == _Symbol &&
           PositionGetInteger(POSITION_MAGIC) == MagicNumber);
}

bool HasOwnPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) != 0 && IsOwnPosition())
         return true;
   return false;
}

bool NettingConflict()
{
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      return false;
   return (PositionSelect(_Symbol) && PositionGetInteger(POSITION_MAGIC) != MagicNumber);
}

// ดูจากประวัติ จึงไม่เทรดซ้ำหลังรีสตาร์ท
bool TradedSince(const datetime from)
{
   if(!HistorySelect(from, TimeCurrent() + 60))
   {
      Log("ERROR HistorySelect | GetLastError=" + IntegerToString(GetLastError()));
      return true;   // ไม่แน่ใจ = งดเทรด
   }
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(HistoryDealGetString(deal, DEAL_SYMBOL) == _Symbol &&
         HistoryDealGetInteger(deal, DEAL_MAGIC) == MagicNumber &&
         HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
         return true;
   }
   return false;
}

bool SpreadAllowed()
{
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(MaxSpreadPoints > 0 && spread > MaxSpreadPoints)
   {
      Log("Skip: spread " + IntegerToString(spread) + " pts");
      return false;
   }
   return true;
}

bool RangeSizeAllowed()
{
   double pts = (g_range.high - g_range.low) / _Point;
   if((MinRangePoints > 0 && pts < MinRangePoints) || (MaxRangePoints > 0 && pts > MaxRangePoints))
   {
      Log(StringFormat("Skip: range size %.0f pts", pts));
      return false;
   }
   return true;
}

// เงินที่เสียเมื่อชน SL (ไม่รวม commission/swap/slippage), 0 = คำนวณไม่ได้
double LossAtStop(const ENUM_ORDER_TYPE type, const double lots, const double entry, const double sl)
{
   double profit = 0;
   if(!OrderCalcProfit(type, _Symbol, lots, entry, sl, profit) || profit >= 0)
      return 0;
   return -profit;
}

double CalcLotSize(const ENUM_ORDER_TYPE type, const double entry, const double sl, const bool verbose = true)
{
   double lots = 0;
   if(!UseDynamicLot)
      lots = FloorLot(FixedLot);
   else
   {
      double perLot = LossAtStop(type, 1.0, entry, sl);
      if(perLot > 0)
         lots = FloorLot(AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0 / perLot);
   }
   if(lots <= 0 && verbose)
      Log("Skip: lot below broker minimum or cannot be calculated | GetLastError=" + IntegerToString(GetLastError()));
   return lots;
}

bool HasEnoughMargin(const ENUM_ORDER_TYPE type, const double lots, const double price)
{
   double margin = 0;
   if(!OrderCalcMargin(type, _Symbol, lots, price, margin))
   {
      Log("ERROR OrderCalcMargin | GetLastError=" + IntegerToString(GetLastError()));
      return false;
   }
   if(margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
   {
      Log(StringFormat("Skip: not enough margin, need %.2f", margin));
      return false;
   }
   return true;
}
