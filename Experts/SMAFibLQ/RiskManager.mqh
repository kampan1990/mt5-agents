//+------------------------------------------------------------------+
//| RiskManager.mqh                                                   |
//| SMAFibLQ EA - Lot sizing (% balance), Max Drawdown, spread        |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict

class CRiskManager
{
private:
   string m_symbol;
   long   m_magic;
   double m_riskPct;
   double m_maxDDPct;
   string m_gvPeak;
   string m_gvHalt;
   double m_peak;
   bool   m_halted;

public:
   void Init(const string sym, const long magic, const double riskPct, const double maxDDPct)
   {
      m_symbol = sym; m_magic = magic; m_riskPct = riskPct; m_maxDDPct = maxDDPct;
      m_gvPeak = "SMAFibLQ_peak_" + IntegerToString(magic);
      m_gvHalt = "SMAFibLQ_halt_" + IntegerToString(magic);
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      m_peak   = GlobalVariableCheck(m_gvPeak) ? GlobalVariableGet(m_gvPeak) : eq;
      if(eq > m_peak) m_peak = eq;
      m_halted = GlobalVariableCheck(m_gvHalt) && GlobalVariableGet(m_gvHalt) > 0;
      GlobalVariableSet(m_gvPeak, m_peak);
   }

   bool   IsHalted() { return m_halted; }
   double Peak()     { return m_peak; }

   // ล้างสถานะหยุดเทรด (เรียกเมื่อผู้ใช้ตั้งใจรีเซ็ต)
   void ResetHalt()
   {
      m_halted = false;
      m_peak = AccountInfoDouble(ACCOUNT_EQUITY);
      GlobalVariableSet(m_gvHalt, 0);
      GlobalVariableSet(m_gvPeak, m_peak);
   }

   // อัปเดต peak และตรวจ drawdown; คืน true เมื่อ "เพิ่งเกิน" threshold (ให้ผู้เรียกปิดไม้)
   bool CheckDrawdown(double &ddPct)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq > m_peak) { m_peak = eq; GlobalVariableSet(m_gvPeak, m_peak); }
      ddPct = (m_peak > 0) ? (m_peak - eq) / m_peak * 100.0 : 0.0;
      if(m_maxDDPct > 0 && ddPct >= m_maxDDPct && !m_halted)
      {
         m_halted = true;
         GlobalVariableSet(m_gvHalt, 1);
         return true;
      }
      return false;
   }

   // lot จาก % ของ balance และระยะ SL จริง (OrderCalcProfit รองรับทุก symbol)
   // คืน 0 ถ้าคำนวณไม่ได้ หรือ lot ขั้นต่ำเสี่ยงเกิน 2 เท่าของที่ตั้งไว้
   // divisor = จำนวนไม้ที่แบ่ง risk ร่วมกัน (risk รวมของทั้งกลุ่ม = m_riskPct)
   double CalcLot(const ENUM_ORDER_TYPE type, const double entry, const double sl, const double divisor = 1.0)
   {
      double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * m_riskPct / 100.0 / MathMax(1.0, divisor);
      double profit = 0;
      if(!OrderCalcProfit(type, m_symbol, 1.0, entry, sl, profit) || profit == 0)
      {
         LogError("CalcLot/OrderCalcProfit");
         return 0;
      }
      double lossPerLot = MathAbs(profit);
      double lot = NormalizeVolume(m_symbol, riskMoney / lossPerLot);
      double vmin = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      if(lot <= vmin && vmin * lossPerLot > riskMoney * 2.0)
      {
         Log(StringFormat("ข้ามสัญญาณ: lot ขั้นต่ำ %.2f เสี่ยง %.2f > 2x ที่ตั้งไว้ %.2f", vmin, vmin * lossPerLot, riskMoney));
         return 0;
      }
      return lot;
   }

   bool MarginOK(const ENUM_ORDER_TYPE type, const double lot, const double price)
   {
      double need = 0;
      if(!OrderCalcMargin(type, m_symbol, lot, price, need)) return false;
      return AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= need * 1.5;
   }

   int CountPositions()
   {
      int n = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         n++;
      }
      return n;
   }
};
