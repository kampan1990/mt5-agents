//+------------------------------------------------------------------+
//| RiskManager.mqh                                                   |
//| DivRegime EA - Lot sizing, Drawdown, Daily loss, Max trades       |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict
#ifndef DIVREGIME_RISK_MQH
#define DIVREGIME_RISK_MQH

#include "Logger.mqh"
#include "Utils.mqh"

class CRiskManager
{
private:
   string m_symbol;
   long   m_magic;
   double m_riskPct;        // % ของ balance ต่อไม้
   double m_maxDDPct;       // Max drawdown % จาก peak equity
   double m_dailyLossPct;   // ขาดทุนสูงสุด/วัน % ของ equity ต้นวัน (0 = ปิด)
   int    m_maxTrades;
   string m_gvPeak;         // GlobalVariable: peak equity (คงอยู่ข้ามการรีสตาร์ท)
   string m_gvDayEq;        // GlobalVariable: equity ต้นวัน
   string m_gvDay;          // GlobalVariable: วันที่ของ m_gvDayEq
   double m_peak;
   double m_dayEquity;

   int DayKey()
   {
      MqlDateTime dt;
      TimeToStruct(TimeCurrent(), dt);
      return dt.year * 10000 + dt.mon * 100 + dt.day;
   }

public:
   //--- ตั้งค่าเริ่มต้น และโหลด peak/day equity ที่เคยบันทึกไว้
   void Init(const string sym, const long magic, const double riskPct, const double maxDDPct,
             const double dailyLossPct, const int maxTrades)
   {
      m_symbol = sym; m_magic = magic; m_riskPct = riskPct; m_maxDDPct = maxDDPct;
      m_dailyLossPct = dailyLossPct; m_maxTrades = maxTrades;
      string k = "DivRegime_" + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)) + "_" + IntegerToString(magic);
      m_gvPeak = k + "_peak"; m_gvDayEq = k + "_dayeq"; m_gvDay = k + "_day";
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      m_peak = GlobalVariableCheck(m_gvPeak) ? GlobalVariableGet(m_gvPeak) : eq;
      if(eq > m_peak) m_peak = eq;
      GlobalVariableSet(m_gvPeak, m_peak);
      m_dayEquity = eq;
      if(GlobalVariableCheck(m_gvDay) && (int)GlobalVariableGet(m_gvDay) == DayKey())
         m_dayEquity = GlobalVariableGet(m_gvDayEq);
      else { GlobalVariableSet(m_gvDay, DayKey()); GlobalVariableSet(m_gvDayEq, eq); }
   }

   //--- เรียกทุก tick: อัปเดต peak equity และรีเซ็ต equity ต้นวัน
   void Update()
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq > m_peak) { m_peak = eq; GlobalVariableSet(m_gvPeak, m_peak); }
      if((int)GlobalVariableGet(m_gvDay) != DayKey())
      {
         m_dayEquity = eq;
         GlobalVariableSet(m_gvDay, DayKey());
         GlobalVariableSet(m_gvDayEq, eq);
      }
   }

   //--- Drawdown ปัจจุบัน % จาก peak equity
   double CurrentDrawdownPct()
   {
      if(m_peak <= 0) return 0;
      return (m_peak - AccountInfoDouble(ACCOUNT_EQUITY)) / m_peak * 100.0;
   }

   //--- true เมื่อ drawdown เกินกำหนด (ต้องหยุดเทรด)
   bool IsDrawdownExceeded()
   {
      return m_maxDDPct > 0 && CurrentDrawdownPct() >= m_maxDDPct;
   }

   //--- true เมื่อขาดทุนวันนี้เกินกำหนด
   bool IsDailyLossExceeded()
   {
      if(m_dailyLossPct <= 0 || m_dayEquity <= 0) return false;
      double lossPct = (m_dayEquity - AccountInfoDouble(ACCOUNT_EQUITY)) / m_dayEquity * 100.0;
      return lossPct >= m_dailyLossPct;
   }

   //--- จำนวนไม้ที่เปิดอยู่ของ EA นี้ (symbol + magic)
   int CountOpenTrades()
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

   //--- เปิดไม้ใหม่ได้ไหม (ไม่เกิน max trades)
   bool CanOpenNewTrade() { return CountOpenTrades() < m_maxTrades; }

   //--- คำนวณ lot จาก risk % ของ balance และระยะ SL
   //    return: lot (0 ถ้า lot ขั้นต่ำเสี่ยงเกินกำหนด หรือคำนวณไม่ได้)
   double CalculateLot(const ENUM_ORDER_TYPE type, const double entry, const double sl)
   {
      double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * m_riskPct / 100.0;
      double pnl = 0;
      if(!OrderCalcProfit(type, m_symbol, 1.0, entry, sl, pnl) || pnl >= 0)
      {
         LogError("CalculateLot/OrderCalcProfit");
         return 0;
      }
      double lot = NormalizeVolumeDown(m_symbol, riskMoney / (-pnl));
      if(lot <= 0)
         Log(StringFormat("Lot too small: risk %.2f needs < min volume (loss/lot=%.2f) - skip", riskMoney, -pnl));
      return lot;
   }

   //--- margin พอสำหรับไม้นี้ไหม
   bool MarginOK(const ENUM_ORDER_TYPE type, const double lot, const double price)
   {
      double need = 0;
      if(!OrderCalcMargin(type, m_symbol, lot, price, need)) return false;
      return AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= need * 1.5;
   }
};

#endif
