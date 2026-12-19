//+------------------------------------------------------------------+
//| Strategy.mqh                                                      |
//| SMAFibLQ EA - Signal logic (แปลงจาก Pine indicator)                |
//|  - SMA entry : แตะ SMA1440/720, ทิศตาม SMA200, SL=swing, TP=SMA20  |
//|  - Fib entry : แตะ Fib Extension 161.8% ของ swing                  |
//|  - LQ filter : Equal High/Low sweep (optional)                    |
//|  - D&S filter: Demand/Supply 200 แท่ง (optional)                   |
//| ทุกสัญญาณประเมินจาก "แท่งที่ปิดแล้ว" (shift 1) ไม่ repaint            |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict
#include "Utils.mqh"

struct SSignal
{
   int    dir;      // 1 = Buy, -1 = Sell, 0 = none
   double sl;
   double tp;
   string reason;
};

struct SStratCfg
{
   int    swingSLLen;      // ระยะหา swing สำหรับ SL
   double slBufferPts;     // buffer เพิ่มจาก swing (points)
   int    fibLen;          // ระยะ swing คำนวณ Fib
   double fibSLATR;        // SL ของ Fib entry = ATR x ค่านี้ เลยจุดแตะ
   double fibRR;           // RR สำรองเมื่อ SMA20 ไม่อยู่ฝั่งกำไร
   bool   useSMAEntry;
   bool   useFibEntry;
   double minRR;           // RR ขั้นต่ำ (0 = ปิด)
   bool   useLQ;           // ต้องมี LQ sweep ก่อนเข้า
   int    lqPivLen;
   double lqTolPct;
   int    lqLookback;
   int    lqSweepBars;
   bool   useDS;           // บล็อกการเข้าสวนโซน D&S
   int    dsLookback;
   double dsImpulseK;
   int    atrPeriod;
};

class CStrategy
{
private:
   string    m_sym;
   ENUM_TIMEFRAMES m_tf;
   SStratCfg m_c;
   int       h20, h55, h200, h720, h1440, hATR;
   MqlRates  m_r[];
   double    m_atr[];
   int       m_need;

   bool Load()
   {
      m_need = MathMax(MathMax(m_c.dsLookback + 5, m_c.lqLookback + m_c.lqPivLen + 5),
                       MathMax(m_c.fibLen, m_c.swingSLLen) + 5);
      ArraySetAsSeries(m_r, true);
      ArraySetAsSeries(m_atr, true);
      if(CopyRates(m_sym, m_tf, 0, m_need, m_r) != m_need) return false;
      if(CopyBuffer(hATR, 0, 0, m_need, m_atr) != m_need) return false;
      return true;
   }

   // --- Liquidity sweep: wick ทะลุ Equal Low/High แล้วปิดกลับ ภายใน lqSweepBars แท่งล่าสุด
   bool LQSweep(const int dir)
   {
      int piv[2]; int found = 0;
      double lv[2];
      int L = m_c.lqPivLen;
      for(int s = 1 + L; s < m_c.lqLookback && found < 2; s++)
      {
         bool isPiv = true;
         for(int k = 1; k <= L && isPiv; k++)
         {
            if(dir > 0) { if(m_r[s].low  >= m_r[s-k].low  || m_r[s].low  >  m_r[s+k].low)  isPiv = false; }
            else        { if(m_r[s].high <= m_r[s-k].high || m_r[s].high <  m_r[s+k].high) isPiv = false; }
         }
         if(!isPiv) continue;
         piv[found] = s;
         lv[found]  = (dir > 0) ? m_r[s].low : m_r[s].high;
         found++;
      }
      if(found < 2) return false;
      if(MathAbs(lv[0] - lv[1]) / lv[1] > m_c.lqTolPct / 100.0) return false;
      double level = (dir > 0) ? MathMin(lv[0], lv[1]) : MathMax(lv[0], lv[1]);
      for(int b = 1; b <= m_c.lqSweepBars && b < piv[0]; b++)
      {
         if(dir > 0 && m_r[b].low  < level && m_r[b].close > level) return true;
         if(dir < 0 && m_r[b].high > level && m_r[b].close < level) return true;
      }
      return false;
   }

   // --- ราคาอยู่ในโซน Demand/Supply (ตาม Pine: แท่ง impulse ย้อนหลัง dsLookback แท่ง)
   bool InZone(const double price, const bool demand)
   {
      for(int i = 2; i <= m_c.dsLookback && i + 1 < m_need; i++)
      {
         double body = MathAbs(m_r[i].close - m_r[i].open);
         double thr  = m_atr[i] * m_c.dsImpulseK;
         if(thr <= 0 || body <= thr) continue;
         bool bull = m_r[i].close > m_r[i].open;
         if(demand && bull)
         {
            double top = MathMax(m_r[i+1].open, m_r[i+1].close);
            double bot = m_r[i+1].low;
            if(price <= top && price >= bot) return true;
         }
         if(!demand && !bull)
         {
            double top = m_r[i+1].high;
            double bot = MathMin(m_r[i+1].open, m_r[i+1].close);
            if(price <= top && price >= bot) return true;
         }
      }
      return false;
   }

   // ตรวจ SL/TP ถูกฝั่ง ห่างพอ และ RR ผ่านเกณฑ์
   bool ValidSLTP(const int dir, const double entry, const double sl, const double tp)
   {
      double minD = MinStopDistance(m_sym) + SymbolInfoDouble(m_sym, SYMBOL_POINT) * 2;
      if(dir > 0) { if(sl >= entry - minD || tp <= entry + minD) return false; }
      else        { if(sl <= entry + minD || tp >= entry - minD) return false; }
      double risk = MathAbs(entry - sl), reward = MathAbs(tp - entry);
      if(m_c.minRR > 0 && reward / risk < m_c.minRR) return false;
      return true;
   }

   void Finish(SSignal &sig, const int dir, const double entry, double sl, double tp, const string why)
   {
      int dg = (int)SymbolInfoInteger(m_sym, SYMBOL_DIGITS);
      sl = NormalizeDouble(sl, dg);
      tp = NormalizeDouble(tp, dg);
      if(!ValidSLTP(dir, entry, sl, tp)) return;
      if(m_c.useLQ && !LQSweep(dir))     return;
      if(m_c.useDS && InZone(entry, dir < 0)) return; // Buy ห้ามอยู่ใน Supply, Sell ห้ามอยู่ใน Demand
      sig.dir = dir; sig.sl = sl; sig.tp = tp; sig.reason = why;
   }

public:
   bool Init(const string sym, const ENUM_TIMEFRAMES tf, const SStratCfg &cfg)
   {
      m_sym = sym; m_tf = tf; m_c = cfg;
      h20   = iMA(sym, tf, 20,   0, MODE_SMA, PRICE_CLOSE);
      h55   = iMA(sym, tf, 55,   0, MODE_SMA, PRICE_CLOSE);
      h200  = iMA(sym, tf, 200,  0, MODE_SMA, PRICE_CLOSE);
      h720  = iMA(sym, tf, 720,  0, MODE_SMA, PRICE_CLOSE);
      h1440 = iMA(sym, tf, 1440, 0, MODE_SMA, PRICE_CLOSE);
      hATR  = iATR(sym, tf, cfg.atrPeriod);
      return (h20 != INVALID_HANDLE && h55 != INVALID_HANDLE && h200 != INVALID_HANDLE &&
              h720 != INVALID_HANDLE && h1440 != INVALID_HANDLE && hATR != INVALID_HANDLE);
   }

   void Deinit()
   {
      int hs[6] = {h20, h55, h200, h720, h1440, hATR};
      for(int i = 0; i < 6; i++) if(hs[i] != INVALID_HANDLE) IndicatorRelease(hs[i]);
   }

   // ประเมินสัญญาณจากแท่งที่เพิ่งปิด; ask/bid = ราคา ณ ตอนจะเข้า
   SSignal Evaluate(const double ask, const double bid)
   {
      SSignal sig; sig.dir = 0; sig.sl = 0; sig.tp = 0; sig.reason = "";
      if(!Load()) return sig;

      double s20a, s20b, s200a, s200b, s720a, s720b, s1440a, s1440b, tmp;
      if(!Read2(h20, s20a, tmp) || !Read2(h200, s200a, s200b) ||
         !Read2(h720, s720a, s720b) || !Read2(h1440, s1440a, s1440b))
         return sig;   // ข้อมูลไม่พอสำหรับ SMA 1440 (ต้องมีอย่างน้อย ~1440 แท่ง)

      double hi1 = m_r[1].high, lo1 = m_r[1].low, cl1 = m_r[1].close, cl2 = m_r[2].close;
      double atr = m_atr[1];
      double pt  = SymbolInfoDouble(m_sym, SYMBOL_POINT);

      // ---------- 1) SMA entry ----------
      if(m_c.useSMAEntry)
      {
         bool crossMajor = ((cl2 < s1440b) != (cl1 < s1440a)) || ((cl2 < s720b) != (cl1 < s720a));
         bool rangeTouch = (lo1 <= s1440a && hi1 >= s1440a) || (lo1 <= s720a && hi1 >= s720a);
         if(crossMajor || rangeTouch)
         {
            if(cl1 > s200a)
            {
               double sl = lo1;
               for(int i = 2; i <= m_c.swingSLLen; i++) sl = MathMin(sl, m_r[i].low);
               Finish(sig, 1, ask, sl - m_c.slBufferPts * pt, s20a, "SMA entry BUY (touch 1440/720)");
            }
            else if(cl1 < s200a)
            {
               double sl = hi1;
               for(int i = 2; i <= m_c.swingSLLen; i++) sl = MathMax(sl, m_r[i].high);
               Finish(sig, -1, bid, sl + m_c.slBufferPts * pt, s20a, "SMA entry SELL (touch 1440/720)");
            }
            if(sig.dir != 0) return sig;
         }
      }

      // ---------- 2) Fib 161.8% entry ----------
      if(m_c.useFibEntry)
      {
         double swHi = hi1, swLo = lo1;
         for(int i = 2; i <= m_c.fibLen; i++)
         {
            swHi = MathMax(swHi, m_r[i].high);
            swLo = MathMin(swLo, m_r[i].low);
         }
         double rng = swHi - swLo;
         if(rng > 0 && atr > 0)
         {
            double fibL = swHi - rng * 1.618;   // ใต้ swing low -> Buy
            double fibS = swLo + rng * 1.618;   // เหนือ swing high -> Sell
            double lo2 = m_r[2].low, hi2 = m_r[2].high;
            bool touchL = ((lo2 < fibL) != (lo1 < fibL)) || (lo1 <= fibL && cl1 > fibL);
            bool touchS = ((hi2 < fibS) != (hi1 < fibS)) || (hi1 >= fibS && cl1 < fibS);
            if(touchL)
            {
               double sl = MathMin(lo1, fibL) - atr * m_c.fibSLATR;
               double tp = (s20a > ask + MinStopDistance(m_sym)) ? s20a : ask + (ask - sl) * m_c.fibRR;
               Finish(sig, 1, ask, sl, tp, "Fib 161.8% BUY");
            }
            else if(touchS)
            {
               double sl = MathMax(hi1, fibS) + atr * m_c.fibSLATR;
               double tp = (s20a < bid - MinStopDistance(m_sym)) ? s20a : bid - (sl - bid) * m_c.fibRR;
               Finish(sig, -1, bid, sl, tp, "Fib 161.8% SELL");
            }
         }
      }
      return sig;
   }
};
