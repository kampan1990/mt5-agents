//+------------------------------------------------------------------+
//| Strategy.mqh - EMA 1440 / 720 / 55 (แยกตาม Timeframe)               |
//| EMA3M1 EA | Version: 1.2.0                                        |
//|                                                                   |
//| BUY : ราคา > EMA720 และ > EMA1440, EMA55 ชันขึ้น, ราคาย่อใกล้ EMA55,    |
//|       แท่งเขียวยืนยันปิดเหนือ EMA55                                   |
//| SELL: กลับด้านกัน                                                   |
//| NO TRADE: EMA 3 เส้นพันกัน / ราคาแกว่งตัดเส้น 55 ถี่ / ยังไม่มีแท่งยืนยัน|
//| (ไม่ไล่ราคา: ปิดห่างจาก EMA55 เกิน maxChaseATR = ไม่เข้า)               |
//+------------------------------------------------------------------+
#property strict

#define SIG_NONE  0
#define SIG_BUY   1
#define SIG_SELL -1

struct StratCfg
{
   bool   usePullback;    // ตามภาพ: BUY/SELL ที่ย่อใกล้ EMA55
   bool   useBounce;      // (เสริม) เด้งจากกำแพง 720/1440 ตามโพสต์
   double nearATR;        // ย่อ "ใกล้" EMA55 = ไส้เทียนอยู่ใน ±ค่านี้ x ATR
   double maxChaseATR;    // ปิดห่าง EMA55 เกินนี้ = ไล่ราคา ไม่เข้า
   int    slopeBars;      // ดูความชัน EMA55 ย้อนหลังกี่แท่ง
   double slopeMinATR;    // EMA55 ต้องขยับอย่างน้อยค่านี้ x ATR ในช่วง slopeBars
   double squeezeATR;     // (max-min ของ 3 เส้น) < ค่านี้ x ATR = พันกัน
   int    chopBars;       // ตรวจการแกว่งย้อนหลังกี่แท่ง
   int    chopMaxCross;   // ปิดตัดข้าม EMA55 เกินกี่ครั้ง = แกว่ง ไม่เทรด
   double touchATR;       // (bounce) ระยะ "แตะกำแพง"
};

class CStrategy
{
private:
   string m_symbol;
   ENUM_TIMEFRAMES m_tf;
   int    m_h55, m_h720, m_h1440, m_hATR;
   StratCfg m_c;

   bool Get(const int h, const int shift, double &v)
   {
      double b[1];
      if(CopyBuffer(h, 0, shift, 1, b) != 1) return false;
      v = b[0];
      return v > 0;
   }

public:
   double LastATR, E55, E720, E1440, Close1;
   int    Trend;      // 1 = ราคาเหนือ 720&1440 + 55 ชันขึ้น, -1 = กลับกัน, 0 = ไม่ชัด
   bool   Squeeze;    // 3 เส้นพันกัน
   bool   Choppy;     // ราคาแกว่งตัดเส้น 55 ถี่
   bool   Ready;

   bool Init(const string sym, const ENUM_TIMEFRAMES tf, const int p55, const int p720,
             const int p1440, const int atrP, const StratCfg &cfg)
   {
      m_symbol = sym; m_tf = tf; m_c = cfg;
      Ready = false; Trend = 0; Squeeze = false; Choppy = false;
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

   // อ่านค่าของแท่งที่ปิดแล้ว (shift 1) + คำนวณสถานะเทรนด์/พันกัน/แกว่ง
   bool Refresh()
   {
      double atr;
      Ready = Get(m_h55, 1, E55) && Get(m_h720, 1, E720) && Get(m_h1440, 1, E1440) && Get(m_hATR, 1, atr);
      if(!Ready) return false;
      LastATR = atr;
      Close1  = iClose(m_symbol, m_tf, 1);

      double hi = MathMax(E55, MathMax(E720, E1440));
      double lo = MathMin(E55, MathMin(E720, E1440));
      Squeeze = (hi - lo) < m_c.squeezeATR * atr;

      int n = MathMax(m_c.slopeBars + 1, m_c.chopBars + 1);
      double e[], cl[];
      ArraySetAsSeries(e, true); ArraySetAsSeries(cl, true);
      if(CopyBuffer(m_h55, 0, 1, n, e) != n || CopyClose(m_symbol, m_tf, 1, n, cl) != n)
      { Ready = false; return false; }

      // ความชัน EMA55 (shift1 เทียบ shift 1+slopeBars)
      double slope = e[0] - e[m_c.slopeBars];
      bool slopeUp = slope >  m_c.slopeMinATR * atr;
      bool slopeDn = slope < -m_c.slopeMinATR * atr;

      // ราคาตัดข้าม EMA55 ถี่ = แกว่งใกล้เส้น
      int cross = 0;
      for(int k = 0; k < m_c.chopBars; k++)
         if((cl[k] > e[k]) != (cl[k + 1] > e[k + 1])) cross++;
      Choppy = cross > m_c.chopMaxCross;

      Trend = 0;
      if(Close1 > E720 && Close1 > E1440 && slopeUp) Trend = 1;
      if(Close1 < E720 && Close1 < E1440 && slopeDn) Trend = -1;
      return true;
   }

   // ประเมินสัญญาณจากแท่งที่ปิดแล้ว = รอแท่งคอนเฟิร์ม
   int Evaluate(string &reason)
   {
      reason = "";
      if(!Refresh()) { reason = "indicator not ready"; return SIG_NONE; }
      if(Squeeze) { reason = "NO TRADE: EMA พันกัน"; return SIG_NONE; }
      if(Choppy)  { reason = "NO TRADE: ราคาแกว่ง"; return SIG_NONE; }

      double atr = LastATR;
      double o = iOpen(m_symbol, m_tf, 1), c = Close1;
      double h = iHigh(m_symbol, m_tf, 1), l = iLow(m_symbol, m_tf, 1);
      bool bull = c > o, bear = c < o;
      double nearD = m_c.nearATR * atr, chase = m_c.maxChaseATR * atr;

      // ---- 1) ตามภาพ: ย่อใกล้ EMA55 + แท่งยืนยัน ----
      if(m_c.usePullback)
      {
         if(Trend == 1 && bull && c > E55 && (c - E55) <= chase && l <= E55 + nearD && l >= E55 - nearD)
         { reason = "BUY pullback EMA55"; return SIG_BUY; }
         if(Trend == -1 && bear && c < E55 && (E55 - c) <= chase && h >= E55 - nearD && h <= E55 + nearD)
         { reason = "SELL pullback EMA55"; return SIG_SELL; }
      }

      // ---- 2) (เสริม) เด้งจากกำแพง 720/1440 ----
      if(m_c.useBounce)
      {
         double walls[2]; walls[0] = E720; walls[1] = E1440;
         string names[2]; names[0] = "EMA720"; names[1] = "EMA1440";
         double tol = m_c.touchATR * atr;
         for(int i = 0; i < 2; i++)
         {
            double w = walls[i];
            if(bull && l <= w + tol && l >= w - tol && c > w)
            { reason = "BUY bounce " + names[i]; return SIG_BUY; }
            if(bear && h >= w - tol && h <= w + tol && c < w)
            { reason = "SELL bounce " + names[i]; return SIG_SELL; }
         }
      }
      return SIG_NONE;
   }
};
