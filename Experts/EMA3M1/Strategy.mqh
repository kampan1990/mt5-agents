//+------------------------------------------------------------------+
//| Strategy.mqh - EMA 1440 / 720 / 55 (แยกตาม Timeframe)               |
//| EMA3M1 EA | Version: 1.0.0                                        |
//|                                                                   |
//| 1440 & 720 = "กำแพง" (แนวรับ/ต้าน)  -> เด้งจากกำแพง (ต้องรอแท่งคอนเฟิร์ม) |
//| 55 = เส้นคุมจังหวะ -> เข้าตามน้ำเมื่อย่อมาแตะ EMA55 ในเทรนด์ที่เรียงตัว     |
//| ถ้า 3 เส้นเบียดกัน (sideways) -> ไม่เทรด                             |
//+------------------------------------------------------------------+
#property strict

#define SIG_NONE  0
#define SIG_BUY   1
#define SIG_SELL -1

class CStrategy
{
private:
   string m_symbol;
   ENUM_TIMEFRAMES m_tf;
   int    m_h55, m_h720, m_h1440, m_hATR;
   bool   m_useBounce, m_usePullback;
   double m_touchATR;     // ระยะที่ถือว่า "แตะกำแพง" (x ATR)
   double m_squeezeATR;   // ถ้า |EMA55-EMA1440| < ค่านี้ x ATR = sideways
   double m_minGapATR;    // ระยะห่างขั้นต่ำระหว่างเส้นเพื่อถือว่าเรียงตัว

   bool Get(const int h, const int shift, double &v)
   {
      double b[1];
      if(CopyBuffer(h, 0, shift, 1, b) != 1) return false;
      v = b[0];
      return v > 0;
   }

public:
   double LastATR, E55, E720, E1440;
   int    Trend;      // 1 = 55>720>1440, -1 = 55<720<1440, 0 = ไม่เรียง
   bool   Squeeze;    // เส้นเบียดกัน (sideways)
   bool   Ready;

   bool Init(const string sym, const ENUM_TIMEFRAMES tf, const int p55, const int p720, const int p1440, const int atrP,
             const bool useBounce, const bool usePullback,
             const double touchATR, const double squeezeATR, const double minGapATR)
   {
      m_symbol = sym; m_tf = tf; Ready = false; Trend = 0; Squeeze = false;
      m_useBounce = useBounce; m_usePullback = usePullback;
      m_touchATR = touchATR; m_squeezeATR = squeezeATR; m_minGapATR = minGapATR;
      m_h55   = iMA(sym, tf, p55,   0, MODE_EMA, PRICE_CLOSE);
      m_h720  = iMA(sym, tf, p720,  0, MODE_EMA, PRICE_CLOSE);
      m_h1440 = iMA(sym, tf, p1440, 0, MODE_EMA, PRICE_CLOSE);
      m_hATR  = iATR(sym, tf, atrP);
      return (m_h55 != INVALID_HANDLE && m_h720 != INVALID_HANDLE &&
              m_h1440 != INVALID_HANDLE && m_hATR != INVALID_HANDLE);
   }

   void Deinit()
   {
      IndicatorRelease(m_h55); IndicatorRelease(m_h720);
      IndicatorRelease(m_h1440); IndicatorRelease(m_hATR);
   }

   // อ่านค่า EMA/ATR ของแท่งที่ปิดแล้ว (ใช้ทั้งแดชบอร์ดและสัญญาณ)
   bool Refresh()
   {
      double e55, e720, e1440, atr;
      Ready = Get(m_h55, 1, e55) && Get(m_h720, 1, e720) && Get(m_h1440, 1, e1440) && Get(m_hATR, 1, atr);
      if(!Ready) return false;
      E55 = e55; E720 = e720; E1440 = e1440; LastATR = atr;
      Trend   = (e55 > e720 && e720 > e1440) ? 1 : ((e55 < e720 && e720 < e1440) ? -1 : 0);
      Squeeze = MathAbs(e55 - e1440) < m_squeezeATR * atr;
      return true;
   }

   // ประเมินสัญญาณจากแท่งที่ปิดแล้ว (shift 1) เท่านั้น = รอแท่งคอนเฟิร์ม
   int Evaluate(string &reason)
   {
      reason = "";
      if(!Refresh()) { reason = "indicator not ready"; return SIG_NONE; }
      double e55 = E55, e720 = E720, e1440 = E1440, atr = LastATR;

      double o = iOpen(m_symbol, m_tf, 1),  c = iClose(m_symbol, m_tf, 1);
      double h = iHigh(m_symbol, m_tf, 1),  l = iLow(m_symbol, m_tf, 1);
      bool bull = c > o, bear = c < o;

      // ตลาดไซด์เวย์: เส้นเบียดกัน
      if(MathAbs(e55 - e1440) < m_squeezeATR * atr) { reason = "squeeze/sideways"; return SIG_NONE; }

      double tol = m_touchATR * atr;

      // ---- 1) เด้งจากกำแพง 720 / 1440 ----
      if(m_useBounce)
      {
         double walls[2]; walls[0] = e720; walls[1] = e1440;
         string names[2]; names[0] = "EMA720"; names[1] = "EMA1440";
         for(int i = 0; i < 2; i++)
         {
            double w = walls[i];
            // BUY: ไส้เทียนลงมาแตะ/ทะลุเล็กน้อย แต่ปิดกลับเหนือกำแพง + แท่งเขียว
            if(bull && l <= w + tol && l >= w - tol && c > w)
            { reason = "Bounce BUY off " + names[i]; return SIG_BUY; }
            // SELL: ไส้เทียนขึ้นไปแตะ แต่ปิดกลับใต้กำแพง + แท่งแดง
            if(bear && h >= w - tol && h <= w + tol && c < w)
            { reason = "Bounce SELL off " + names[i]; return SIG_SELL; }
         }
      }

      // ---- 2) Pullback ตาม EMA55 ในเทรนด์ที่เรียงตัวชัด ----
      if(m_usePullback)
      {
         double gap = m_minGapATR * atr;
         bool up   = (e55 - e720 >= gap) && (e720 - e1440 >= gap);
         bool down = (e720 - e55 >= gap) && (e1440 - e720 >= gap);
         if(up && bull && l <= e55 && c > e55)
         { reason = "Pullback BUY at EMA55 (55>720>1440)"; return SIG_BUY; }
         if(down && bear && h >= e55 && c < e55)
         { reason = "Pullback SELL at EMA55 (55<720<1440)"; return SIG_SELL; }
      }
      return SIG_NONE;
   }
};
