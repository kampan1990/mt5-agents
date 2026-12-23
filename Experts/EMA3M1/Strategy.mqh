//+------------------------------------------------------------------+
//| Strategy.mqh - MA 1440/720/55/20/13 (แยกตาม Timeframe, ค่าเริ่มต้น SMA)               |
//| EMA3M1 EA | Version: 1.4.0                                        |
//|                                                                   |
//| BUY : ราคา > MA720 และ > MA1440, MA55 ชันขึ้น, ราคาย่อใกล้ MA55,    |
//|       แท่งเขียวยืนยันปิดเหนือ MA55                                   |
//| SELL: กลับด้านกัน                                                   |
//| NO TRADE: MA 3 เส้นพันกัน / ราคาแกว่งตัดเส้น 55 ถี่ / ยังไม่มีแท่งยืนยัน|
//| (ไม่ไล่ราคา: ปิดห่างจาก MA55 เกิน maxChaseATR = ไม่เข้า)               |
//+------------------------------------------------------------------+
#property strict

#define SIG_NONE  0
#define SIG_BUY   1
#define SIG_SELL -1

struct StratCfg
{
   bool   usePullback;    // ตามภาพ: BUY/SELL ที่ย่อใกล้ MA55
   bool   useBounce;      // (เสริม) เด้งจากกำแพง 720/1440 ตามโพสต์
   double nearATR;        // ย่อ "ใกล้" MA55 = ไส้เทียนอยู่ใน ±ค่านี้ x ATR
   double maxChaseATR;    // ปิดห่าง MA55 เกินนี้ = ไล่ราคา ไม่เข้า
   int    slopeBars;      // ดูความชัน MA55 ย้อนหลังกี่แท่ง
   double slopeMinATR;    // MA55 ต้องขยับอย่างน้อยค่านี้ x ATR ในช่วง slopeBars
   double squeezeATR;     // (max-min ของ 3 เส้น) < ค่านี้ x ATR = พันกัน
   int    chopBars;       // ตรวจการแกว่งย้อนหลังกี่แท่ง
   int    chopMaxCross;   // ปิดตัดข้าม MA55 เกินกี่ครั้ง = แกว่ง ไม่เทรด
   double touchATR;       // (bounce) ระยะ "แตะกำแพง"
   bool   useRebound;     // Rebound: ราคาลงไปไกลแล้วดีดกลับตัดเหนือ/ใต้ MA55 + แท่งกลับตัว
   double reboundDepthATR;// ก่อนดีด ราคาต้องห่างจาก MA55 อย่างน้อยค่านี้ x ATR (swing low/high)
   int    swingBars;      // ย้อนหลังกี่แท่งเพื่อหา Swing Low/High (ใช้กับ Rebound และ SL)
   int    pbLine;         // เส้นที่ใช้เป็น Pullback line: 13 / 20 / 55
   bool   needMomentum;   // BUY ต้อง MA20 > MA55, SELL ต้อง MA20 < MA55
};

class CStrategy
{
private:
   string m_symbol;
   ENUM_TIMEFRAMES m_tf;
   int    m_h55, m_h720, m_h1440, m_h20, m_h13, m_hATR;
   StratCfg m_c;

   bool Get(const int h, const int shift, double &v)
   {
      double b[1];
      if(CopyBuffer(h, 0, shift, 1, b) != 1) return false;
      v = b[0];
      return v > 0;
   }

public:
   double LastATR, E55, E720, E1440, E20, E13, Close1, Close2, E55prev;
   int    Trend;      // 1 = ราคาเหนือ 720&1440 + 55 ชันขึ้น, -1 = กลับกัน, 0 = ไม่ชัด
   bool   Squeeze;    // 3 เส้นพันกัน
   bool   Choppy;     // ราคาแกว่งตัดเส้น 55 ถี่
   bool   Ready;

   bool Init(const string sym, const ENUM_TIMEFRAMES tf, const int p55, const int p720,
             const int p1440, const int p20, const int p13,
             const ENUM_MA_METHOD method, const int atrP, const StratCfg &cfg)
   {
      m_symbol = sym; m_tf = tf; m_c = cfg;
      Ready = false; Trend = 0; Squeeze = false; Choppy = false;
      m_h55   = iMA(sym, tf, p55,   0, method, PRICE_CLOSE);
      m_h720  = iMA(sym, tf, p720,  0, method, PRICE_CLOSE);
      m_h1440 = iMA(sym, tf, p1440, 0, method, PRICE_CLOSE);
      m_h20   = iMA(sym, tf, p20,   0, method, PRICE_CLOSE);
      m_h13   = iMA(sym, tf, p13,   0, method, PRICE_CLOSE);
      m_hATR  = iATR(sym, tf, atrP);
      return (m_h55 != INVALID_HANDLE && m_h720 != INVALID_HANDLE &&
              m_h1440 != INVALID_HANDLE && m_h20 != INVALID_HANDLE &&
              m_h13 != INVALID_HANDLE && m_hATR != INVALID_HANDLE);
   }

   void Deinit()
   {
      IndicatorRelease(m_h55); IndicatorRelease(m_h720);
      IndicatorRelease(m_h1440); IndicatorRelease(m_h20);
      IndicatorRelease(m_h13); IndicatorRelease(m_hATR);
   }

   // Swing Low / High ของ swingBars แท่งล่าสุดที่ปิดแล้ว (นับจาก shift 1)
   double SwingLow()
   {
      int i = iLowest(m_symbol, m_tf, MODE_LOW, m_c.swingBars, 1);
      return (i < 0) ? 0 : iLow(m_symbol, m_tf, i);
   }
   double SwingHigh()
   {
      int i = iHighest(m_symbol, m_tf, MODE_HIGH, m_c.swingBars, 1);
      return (i < 0) ? 0 : iHigh(m_symbol, m_tf, i);
   }

   // อ่านค่าของแท่งที่ปิดแล้ว (shift 1) + คำนวณสถานะเทรนด์/พันกัน/แกว่ง
   bool Refresh()
   {
      double atr;
      Ready = Get(m_h55, 1, E55) && Get(m_h720, 1, E720) && Get(m_h1440, 1, E1440) &&
              Get(m_h20, 1, E20) && Get(m_h13, 1, E13) && Get(m_hATR, 1, atr);
      if(!Ready) return false;
      LastATR = atr;
      Close1  = iClose(m_symbol, m_tf, 1);
      Close2  = iClose(m_symbol, m_tf, 2);
      if(!Get(m_h55, 2, E55prev)) { Ready = false; return false; }

      double hi = MathMax(E55, MathMax(E720, E1440));
      double lo = MathMin(E55, MathMin(E720, E1440));
      Squeeze = (hi - lo) < m_c.squeezeATR * atr;

      int n = MathMax(m_c.slopeBars + 1, m_c.chopBars + 1);
      double e[], cl[];
      ArraySetAsSeries(e, true); ArraySetAsSeries(cl, true);
      if(CopyBuffer(m_h55, 0, 1, n, e) != n || CopyClose(m_symbol, m_tf, 1, n, cl) != n)
      { Ready = false; return false; }

      // ความชัน MA55 (shift1 เทียบ shift 1+slopeBars)
      double slope = e[0] - e[m_c.slopeBars];
      bool slopeUp = slope >  m_c.slopeMinATR * atr;
      bool slopeDn = slope < -m_c.slopeMinATR * atr;

      // ราคาตัดข้าม MA55 ถี่ = แกว่งใกล้เส้น
      int cross = 0;
      for(int k = 0; k < m_c.chopBars; k++)
         if((cl[k] > e[k]) != (cl[k + 1] > e[k + 1])) cross++;
      Choppy = cross > m_c.chopMaxCross;

      Trend = 0;
      if(Close1 > E720 && Close1 > E1440 && slopeUp && (!m_c.needMomentum || E20 > E55)) Trend = 1;
      if(Close1 < E720 && Close1 < E1440 && slopeDn && (!m_c.needMomentum || E20 < E55)) Trend = -1;
      return true;
   }

   // ประเมินสัญญาณจากแท่งที่ปิดแล้ว = รอแท่งคอนเฟิร์ม
   int Evaluate(string &reason)
   {
      reason = "";
      if(!Refresh()) { reason = "indicator not ready"; return SIG_NONE; }
      if(Squeeze) { reason = "NO TRADE: MA พันกัน"; return SIG_NONE; }
      double atr = LastATR;
      double o = iOpen(m_symbol, m_tf, 1), c = Close1;
      double h = iHigh(m_symbol, m_tf, 1), l = iLow(m_symbol, m_tf, 1);
      bool bull = c > o, bear = c < o;
      double pb = (m_c.pbLine == 13) ? E13 : ((m_c.pbLine == 20) ? E20 : E55);
      string pbn = "MA" + IntegerToString(m_c.pbLine);
      double nearD = m_c.nearATR * atr, chase = m_c.maxChaseATR * atr;

      // ---- 0) Rebound (ตามภาพ XAUUSD M15): ดีดตัดกลับเหนือ/ใต้ MA55 + แท่งกลับตัว ----
      // (ไม่ใช้ตัวกรอง "แกว่ง" เพราะการตัดข้าม MA55 คือตัวสัญญาณเอง)
      if(m_c.useRebound)
      {
         double sLow = SwingLow(), sHigh = SwingHigh();
         if(bull && Close2 <= E55prev && c > E55 && (c - E55) <= chase &&
            sLow > 0 && (E55 - sLow) >= m_c.reboundDepthATR * atr)
         { reason = "BUY rebound MA55"; return SIG_BUY; }
         if(bear && Close2 >= E55prev && c < E55 && (E55 - c) <= chase &&
            sHigh > 0 && (sHigh - E55) >= m_c.reboundDepthATR * atr)
         { reason = "SELL rebound MA55"; return SIG_SELL; }
      }

      if(Choppy && m_c.usePullback) { reason = "NO TRADE: ราคาแกว่ง"; return SIG_NONE; }

      // ---- 1) ตามภาพ: ย่อใกล้ MA55 + แท่งยืนยัน ----
      if(m_c.usePullback)
      {
         if(Trend == 1 && bull && c > pb && (c - pb) <= chase && l <= pb + nearD && l >= pb - nearD)
         { reason = "BUY pullback " + pbn; return SIG_BUY; }
         if(Trend == -1 && bear && c < pb && (pb - c) <= chase && h >= pb - nearD && h <= pb + nearD)
         { reason = "SELL pullback " + pbn; return SIG_SELL; }
      }

      // ---- 2) (เสริม) เด้งจากกำแพง 720/1440 ----
      if(m_c.useBounce)
      {
         double walls[2]; walls[0] = E720; walls[1] = E1440;
         string names[2]; names[0] = "MA720"; names[1] = "MA1440";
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
