//+------------------------------------------------------------------+
//| Strategy.mqh                                                      |
//| DivRegime EA - Hidden divergence + EMA trend regime (Pine port)   |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict
#ifndef DIVREGIME_STRATEGY_MQH
#define DIVREGIME_STRATEGY_MQH

#include "Logger.mqh"

enum ENUM_SIGNAL { SIGNAL_NONE = 0, SIGNAL_BUY = 1, SIGNAL_SELL = -1 };

//--- ผลลัพธ์ของแท่งที่ปิดล่าสุด
struct SRegime
{
   ENUM_SIGNAL signal;      // สัญญาณเข้าเทรด
   bool        bullTrend;   // regime ขาขึ้น
   bool        bearTrend;   // regime ขาลง
   bool        regularBull; // warning: regular bullish divergence
   bool        regularBear; // warning: regular bearish divergence
};

class CDivRegime
{
private:
   string          m_sym;
   ENUM_TIMEFRAMES m_tf;
   int             m_rsiLen, m_pivot, m_memory, m_fastLen, m_slowLen, m_slope, m_warmup;
   bool            m_requireClose;
   int             m_hRsi, m_hFast, m_hSlow, m_hAtr;
   // state (เทียบเท่า valuewhen / barssince ใน Pine)
   bool   m_hasLow, m_hasHigh;
   double m_prevLow, m_prevLowRsi, m_prevHigh, m_prevHighRsi;
   long   m_bar, m_lastHiddenBull, m_lastHiddenBear;
   bool   m_warmed;
   // series buffers (index 0 = แท่งปัจจุบัน, 1 = แท่งปิดล่าสุด)
   double m_rsi[], m_fast[], m_slow[], m_hi[], m_lo[], m_cl[];

   //--- pivot low/high ที่ตำแหน่ง p (เทียบกับ ta.pivotlow/pivothigh)
   bool IsPivotLow(const int p)
   {
      for(int k = 1; k <= m_pivot; k++)
         if(m_lo[p] > m_lo[p - k] || m_lo[p] > m_lo[p + k]) return false;
      return true;
   }
   bool IsPivotHigh(const int p)
   {
      for(int k = 1; k <= m_pivot; k++)
         if(m_hi[p] < m_hi[p - k] || m_hi[p] < m_hi[p + k]) return false;
      return true;
   }

   //--- ประมวลผลแท่งปิดที่ shift s (s=1 คือแท่งปิดล่าสุด)
   void ProcessBar(const int s, SRegime &r)
   {
      m_bar++;
      int p = s + m_pivot;
      bool pl = IsPivotLow(p), ph = IsPivotHigh(p);
      bool hiddenBull = false, hiddenBear = false, regBull = false, regBear = false;

      if(pl)
      {
         if(m_hasLow)
         {
            hiddenBull = m_lo[p] > m_prevLow && m_rsi[p] < m_prevLowRsi;
            regBull    = m_lo[p] < m_prevLow && m_rsi[p] > m_prevLowRsi;
         }
         m_prevLow = m_lo[p]; m_prevLowRsi = m_rsi[p]; m_hasLow = true;
      }
      if(ph)
      {
         if(m_hasHigh)
         {
            hiddenBear = m_hi[p] < m_prevHigh && m_rsi[p] > m_prevHighRsi;
            regBear    = m_hi[p] > m_prevHigh && m_rsi[p] < m_prevHighRsi;
         }
         m_prevHigh = m_hi[p]; m_prevHighRsi = m_rsi[p]; m_hasHigh = true;
      }
      if(hiddenBull) m_lastHiddenBull = m_bar;
      if(hiddenBear) m_lastHiddenBear = m_bar;

      bool bullStruct = m_fast[s] > m_slow[s] && m_slow[s] > m_slow[s + m_slope];
      bool bearStruct = m_fast[s] < m_slow[s] && m_slow[s] < m_slow[s + m_slope];
      bool bullTrend = m_lastHiddenBull >= 0 && (m_bar - m_lastHiddenBull) <= m_memory && bullStruct;
      bool bearTrend = m_lastHiddenBear >= 0 && (m_bar - m_lastHiddenBear) <= m_memory && bearStruct;

      r.signal = SIGNAL_NONE;
      if(hiddenBull && bullStruct && (!m_requireClose || m_cl[s] > m_fast[s])) r.signal = SIGNAL_BUY;
      if(hiddenBear && bearStruct && (!m_requireClose || m_cl[s] < m_fast[s])) r.signal = SIGNAL_SELL;
      r.bullTrend = bullTrend; r.bearTrend = bearTrend;
      r.regularBull = regBull; r.regularBear = regBear;
   }

   bool Load(const int count)
   {
      ArraySetAsSeries(m_rsi, true); ArraySetAsSeries(m_fast, true); ArraySetAsSeries(m_slow, true);
      ArraySetAsSeries(m_hi, true);  ArraySetAsSeries(m_lo, true);   ArraySetAsSeries(m_cl, true);
      if(CopyBuffer(m_hRsi,  0, 0, count, m_rsi)  != count) return false;
      if(CopyBuffer(m_hFast, 0, 0, count, m_fast) != count) return false;
      if(CopyBuffer(m_hSlow, 0, 0, count, m_slow) != count) return false;
      if(CopyHigh(m_sym, m_tf, 0, count, m_hi)  != count) return false;
      if(CopyLow(m_sym,  m_tf, 0, count, m_lo)  != count) return false;
      if(CopyClose(m_sym, m_tf, 0, count, m_cl) != count) return false;
      return true;
   }

public:
   //--- สร้าง indicator handles | return: false ถ้าสร้างไม่ได้
   bool Init(const string sym, const ENUM_TIMEFRAMES tf, const int rsiLen, const int pivot,
             const int memory, const int fastLen, const int slowLen, const int slope,
             const bool requireClose, const int warmup, const int atrLen)
   {
      m_sym = sym; m_tf = tf; m_rsiLen = rsiLen; m_pivot = pivot; m_memory = memory;
      m_fastLen = fastLen; m_slowLen = slowLen; m_slope = slope; m_requireClose = requireClose;
      m_warmup = warmup;
      m_hasLow = m_hasHigh = false; m_bar = 0; m_lastHiddenBull = m_lastHiddenBear = -1; m_warmed = false;
      m_hRsi  = iRSI(sym, tf, rsiLen, PRICE_CLOSE);
      m_hFast = iMA(sym, tf, fastLen, 0, MODE_EMA, PRICE_CLOSE);
      m_hSlow = iMA(sym, tf, slowLen, 0, MODE_EMA, PRICE_CLOSE);
      m_hAtr  = iATR(sym, tf, atrLen);
      if(m_hRsi == INVALID_HANDLE || m_hFast == INVALID_HANDLE || m_hSlow == INVALID_HANDLE || m_hAtr == INVALID_HANDLE)
      {
         LogError("CDivRegime::Init/indicator handle");
         return false;
      }
      return true;
   }

   void Deinit()
   {
      IndicatorRelease(m_hRsi); IndicatorRelease(m_hFast);
      IndicatorRelease(m_hSlow); IndicatorRelease(m_hAtr);
   }

   //--- เรียกเมื่อเกิดแท่งใหม่: ประมวลผลแท่งที่เพิ่งปิด | return: false ถ้าข้อมูลยังไม่พร้อม
   bool OnNewBar(SRegime &r)
   {
      r.signal = SIGNAL_NONE; r.bullTrend = r.bearTrend = r.regularBull = r.regularBear = false;
      int minBars = 2 * m_pivot + m_slope + 5;
      if(!m_warmed)
      {
         int count = m_warmup + minBars;
         if(Bars(m_sym, m_tf) < count) count = Bars(m_sym, m_tf);
         if(count < minBars + 10) return false;
         if(!Load(count)) return false;
         // replay ประวัติจากเก่าไปใหม่ เพื่อสร้าง state ให้เหมือน indicator บนกราฟ
         // (สัญญาณในอดีตถูกทิ้ง ใช้เฉพาะ state ณ แท่งล่าสุด)
         for(int s = count - 1 - 2 * m_pivot - m_slope - 1; s >= 1; s--)
            ProcessBar(s, r);
         m_warmed = true;
         r.signal = SIGNAL_NONE;   // ไม่เทรดจากสัญญาณย้อนหลัง
         return true;
      }
      if(!Load(minBars + 5)) return false;
      ProcessBar(1, r);
      return true;
   }

   //--- ATR ของแท่งปิดล่าสุด | return: 0 ถ้าอ่านไม่ได้
   double Atr()
   {
      double a[];
      if(CopyBuffer(m_hAtr, 0, 1, 1, a) != 1) return 0;
      return a[0];
   }
};

#endif
