//+------------------------------------------------------------------+
//| RiskManager.mqh - Lot sizing, Max Drawdown, Profit Lock (ขั้นบันได)|
//| EMA3M1 EA | Version: 1.0.0                                        |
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

   // Profit lock
   bool   m_lockOn;
   double m_lockStart;    // เริ่มล็อกเมื่อกำไร >= (points)
   double m_lockFirst;    // ล็อกครั้งแรกที่ +points จากราคาเข้า
   double m_lockStep;     // ทุกๆ ราคาวิ่งเพิ่ม (points)
   double m_lockStepGain; // เลื่อน SL เพิ่มครั้งละ (points)

public:
   void Init(const string sym, const long magic, const double riskPct, const double maxDDPct,
             const bool resetHalt)
   {
      m_symbol = sym; m_magic = magic; m_riskPct = riskPct; m_maxDDPct = maxDDPct;
      m_gvPeak = "EMA3M1_peak_" + IntegerToString(magic);
      m_gvHalt = "EMA3M1_halt_" + IntegerToString(magic);
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(resetHalt) { GlobalVariableDel(m_gvPeak); GlobalVariableDel(m_gvHalt); }
      m_peak   = GlobalVariableCheck(m_gvPeak) ? GlobalVariableGet(m_gvPeak) : eq;
      m_halted = GlobalVariableCheck(m_gvHalt) && GlobalVariableGet(m_gvHalt) > 0;
      if(m_peak < eq) m_peak = eq;
      GlobalVariableSet(m_gvPeak, m_peak);
   }

   void InitLock(const bool on, const double start, const double first,
                 const double step, const double stepGain)
   {
      m_lockOn = on; m_lockStart = start; m_lockFirst = first;
      m_lockStep = step; m_lockStepGain = stepGain;
   }

   bool   Halted()  { return m_halted; }

   // ---------- Max Drawdown (จาก equity สูงสุด) ----------
   // คืน true เมื่อเพิ่งเข้าสู่สถานะหยุดเทรด (ให้ EA ปิดทุกไม้)
   bool CheckDrawdown(double &ddPct)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq > m_peak) { m_peak = eq; GlobalVariableSet(m_gvPeak, m_peak); }
      ddPct = (m_peak > 0) ? (m_peak - eq) / m_peak * 100.0 : 0;
      if(!m_halted && m_maxDDPct > 0 && ddPct >= m_maxDDPct)
      {
         m_halted = true;
         GlobalVariableSet(m_gvHalt, 1);
         return true;
      }
      return false;
   }

   // ---------- Position sizing: lot จาก % ของ balance ----------
   // slDist = ระยะ SL (หน่วยราคา) ; คืน 0 ถ้าคำนวณไม่ได้/เสี่ยงเกินที่ตั้งไว้
   double CalcLot(const double slDist)
   {
      double tv = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      if(tv <= 0) tv = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_VALUE);
      double ts = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tv <= 0 || ts <= 0 || slDist <= 0) return 0;

      double riskMoney  = AccountInfoDouble(ACCOUNT_BALANCE) * m_riskPct / 100.0;
      double lossPerLot = slDist / ts * tv;
      double lot = NormalizeVolume(m_symbol, riskMoney / lossPerLot);

      // ถ้า lot ขั้นต่ำเสี่ยงเกิน 2 เท่าของที่ตั้งไว้ -> ไม่เข้า
      if(lot * lossPerLot > riskMoney * 2.0) return 0;
      return lot;
   }

   bool MarginOK(const ENUM_ORDER_TYPE type, const double lot, const double price)
   {
      double need = 0;
      if(!OrderCalcMargin(type, m_symbol, lot, price, need)) return false;
      return AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= need * 1.5;
   }

   // ---------- Profit Lock แบบขั้นบันได ----------
   // กำไร (points) >= start  -> SL = open + first
   // ทุก step points ที่ราคาวิ่งเพิ่ม -> SL เลื่อนตามอีก stepGain points
   // scale = ตัวคูณระยะตาม TF (ดู InpLockScaleByTF)
   // คืน SL ใหม่ (หน่วยราคา) หรือ 0 ถ้าไม่ต้องขยับ  (SL ขยับไปทางกำไรอย่างเดียว ไม่ถอย)
   double LockedSL(const bool isBuy, const double open, const double curSL, const double scale)
   {
      if(!m_lockOn) return 0;
      double pt  = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double cur = isBuy ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                         : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      double profitPts = (isBuy ? cur - open : open - cur) / pt;
      double lStart = m_lockStart * scale, lFirst = m_lockFirst * scale;
      double lStep = m_lockStep * scale, lGain = m_lockStepGain * scale;
      if(profitPts < lStart) return 0;

      int    n      = (lStep > 0) ? (int)MathFloor((profitPts - lStart) / lStep) : 0;
      double lockPts = lFirst + n * lGain;
      double target  = isBuy ? open + lockPts * pt : open - lockPts * pt;

      // ต้องห่างจากราคาปัจจุบันตาม stops level
      double minDist = MinStopDistance(m_symbol) + pt;
      if(isBuy)  target = MathMin(target, cur - minDist);
      else       target = MathMax(target, cur + minDist);
      target = NormalizePrice(m_symbol, target);

      // ต้องดีกว่า SL เดิมอย่างน้อย 1 tick
      double ts = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(curSL > 0)
      {
         if(isBuy  && target <= curSL + ts * 0.5) return 0;
         if(!isBuy && target >= curSL - ts * 0.5) return 0;
      }
      // ห้ามล็อกต่ำกว่าราคาเข้า (SL ต้องอยู่ฝั่งกำไรเท่านั้น)
      if(isBuy  && target <= open) return 0;
      if(!isBuy && target >= open) return 0;
      return target;
   }
};
