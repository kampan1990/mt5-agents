//+------------------------------------------------------------------+
//| RiskManager.mqh - Lot จาก % balance, Max DD, ลิมิตรายวัน, spread   |
//| TDAPro EA | Version: 1.0.0                                        |
//+------------------------------------------------------------------+
#property strict

class CRiskManager
{
private:
   string m_sym;
   long   m_magic;
   double m_riskPct, m_maxDD, m_dailyLossPct;
   string m_peakKey, m_haltKey;

public:
   void Init(const string sym, const long magic, const double riskPct,
             const double maxDDPct, const double dailyLossPct)
   {
      m_sym = sym; m_magic = magic; m_riskPct = riskPct;
      m_maxDD = maxDDPct; m_dailyLossPct = dailyLossPct;
      m_peakKey = "TDA_peak_" + IntegerToString(magic);
      m_haltKey = "TDA_halt_" + IntegerToString(magic);
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(!GlobalVariableCheck(m_peakKey) || GlobalVariableGet(m_peakKey) < eq)
         GlobalVariableSet(m_peakKey, eq);
   }

   void ResetHalt()
   {
      GlobalVariableDel(m_haltKey);
      GlobalVariableSet(m_peakKey, AccountInfoDouble(ACCOUNT_EQUITY));
   }

   bool IsHalted() { return GlobalVariableCheck(m_haltKey); }

   // true = drawdown เกิน threshold -> หยุดเทรด (จำไว้ข้ามการรีสตาร์ท)
   bool CheckMaxDrawdown(double &ddPct)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      double peak = GlobalVariableCheck(m_peakKey) ? GlobalVariableGet(m_peakKey) : eq;
      if(eq > peak) { peak = eq; GlobalVariableSet(m_peakKey, peak); }
      ddPct = (peak > 0) ? (peak - eq) / peak * 100.0 : 0;
      if(m_maxDD > 0 && ddPct >= m_maxDD)
      {
         GlobalVariableSet(m_haltKey, 1);
         return true;
      }
      return IsHalted();
   }

   datetime DayStart()
   {
      MqlDateTime dt;
      TimeToStruct(TimeCurrent(), dt);
      dt.hour = 0; dt.min = 0; dt.sec = 0;
      return StructToTime(dt);
   }

   // P/L วันนี้ = ไม้ที่ปิดแล้ว + floating
   double DailyPnL()
   {
      double sum = 0;
      if(HistorySelect(DayStart(), TimeCurrent() + 60))
      {
         for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
         {
            ulong t = HistoryDealGetTicket(i);
            if(t == 0) continue;
            if(HistoryDealGetInteger(t, DEAL_MAGIC) != m_magic) continue;
            long type = HistoryDealGetInteger(t, DEAL_TYPE);
            if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL) continue;
            sum += HistoryDealGetDouble(t, DEAL_PROFIT) + HistoryDealGetDouble(t, DEAL_SWAP)
                 + HistoryDealGetDouble(t, DEAL_COMMISSION) + HistoryDealGetDouble(t, DEAL_FEE);
         }
      }
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         sum += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      }
      return sum;
   }

   bool DailyLossHit(double &pnl)
   {
      pnl = DailyPnL();
      if(m_dailyLossPct <= 0) return false;
      return pnl <= -AccountInfoDouble(ACCOUNT_BALANCE) * m_dailyLossPct / 100.0;
   }

   bool SpreadOK(const int maxPoints)
   {
      if(maxPoints <= 0) return true;
      return SymbolInfoInteger(m_sym, SYMBOL_SPREAD) <= maxPoints;
   }

   // Position sizing: lot = (balance x risk%) / ขาดทุนต่อ 1 lot ถ้าโดน SL
   // คืน 0 ถ้า lot ขั้นต่ำของโบรกเกอร์ยังเสี่ยงเกินงบ
   double LotForRisk(const double slDistance)
   {
      double tickVal = SymbolInfoDouble(m_sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
      if(tickVal <= 0) tickVal = SymbolInfoDouble(m_sym, SYMBOL_TRADE_TICK_VALUE);
      double tickSize = SymbolInfoDouble(m_sym, SYMBOL_TRADE_TICK_SIZE);
      if(slDistance <= 0 || tickVal <= 0 || tickSize <= 0) return 0;
      double budget = AccountInfoDouble(ACCOUNT_BALANCE) * m_riskPct / 100.0;
      double lossPerLot = slDistance / tickSize * tickVal;
      double lot = FloorVolume(m_sym, budget / lossPerLot);
      if(lot < SymbolInfoDouble(m_sym, SYMBOL_VOLUME_MIN)) return 0;
      return lot;
   }

   bool MarginOK(const ENUM_ORDER_TYPE type, const double lot, const double price)
   {
      double need = 0;
      if(!OrderCalcMargin(type, m_sym, lot, price, need)) return false;
      return AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= need * 1.5;
   }
};
