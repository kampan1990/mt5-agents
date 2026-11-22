//+------------------------------------------------------------------+
//| Strategy.mqh - Top-Down Analysis: D1/H4 trend -> H1 pullback     |
//|                -> M15 structure break (BOS/CHoCH ตามทิศ H4)       |
//| TDAPro EA | Version: 1.0.0                                        |
//+------------------------------------------------------------------+
#property strict

struct SStratCfg
{
   bool   useD1Filter;     // D1 ต้องไม่สวนทิศ H4
   int    slopeBars;       // จำนวนแท่งวัดความชัน EMA200
   int    h1Bars;          // จำนวนแท่ง H1 ที่ใช้หา impulse/pullback
   double minRetrace;      // pullback ขั้นต่ำ (สัดส่วนของ impulse) = เข้าโซน
   double maxRetrace;      // เกินนี้ถือว่าโครงสร้างพัง
   int    m15Look;         // มองย้อนหลัง M15 กี่แท่งเพื่อหายอดพักตัว
   int    m5SLBars;        // กี่แท่ง M5 สำหรับ SL แบบกระชับ
   double slBufferAtr;     // เผื่อ SL = ATR(M15) x ค่านี้
   double maxSLAtr;        // SL กว้างสุด = ATR(M15) x ค่านี้
   double tp1RR;           // TP1 (1.5R)
   double minTP2RR;        // TP2 ขั้นต่ำ
};

struct STDASignal
{
   int      dir;           // +1 BUY, -1 SELL, 0 ไม่มี
   double   sl, tp1, tp2;
   double   riskDist;      // ระยะ entry->SL
   datetime setupTime;     // เวลาของยอด/ก้นพักตัว (กันเข้าซ้ำ setup เดิม)
   string   reason;
};

class CTDAStrategy
{
private:
   string          m_sym;
   SStratCfg       m_c;
   int             m_d1e200, m_d1e300, m_h4e200, m_h4e300, m_h1atr, m_m15atr;

   int TrendOf(const int h200, const int h300, const ENUM_TIMEFRAMES tf)
   {
      double e2[], e3[];
      ArraySetAsSeries(e2, true); ArraySetAsSeries(e3, true);
      int n = m_c.slopeBars + 1;
      if(CopyBuffer(h200, 0, 1, n, e2) != n) return 0;
      if(CopyBuffer(h300, 0, 1, 1, e3) != 1) return 0;
      double c = iClose(m_sym, tf, 1);
      double slope = e2[0] - e2[n - 1];
      if(c > e2[0] && e2[0] > e3[0] && slope > 0) return 1;
      if(c < e2[0] && e2[0] < e3[0] && slope < 0) return -1;
      return 0;
   }

public:
   bool Init(const string sym, const SStratCfg &cfg)
   {
      m_sym = sym; m_c = cfg;
      m_d1e200 = iMA(sym, PERIOD_D1, 200, 0, MODE_EMA, PRICE_CLOSE);
      m_d1e300 = iMA(sym, PERIOD_D1, 300, 0, MODE_EMA, PRICE_CLOSE);
      m_h4e200 = iMA(sym, PERIOD_H4, 200, 0, MODE_EMA, PRICE_CLOSE);
      m_h4e300 = iMA(sym, PERIOD_H4, 300, 0, MODE_EMA, PRICE_CLOSE);
      m_h1atr  = iATR(sym, PERIOD_H1, 14);
      m_m15atr = iATR(sym, PERIOD_M15, 14);
      return m_d1e200 != INVALID_HANDLE && m_d1e300 != INVALID_HANDLE &&
             m_h4e200 != INVALID_HANDLE && m_h4e300 != INVALID_HANDLE &&
             m_h1atr != INVALID_HANDLE && m_m15atr != INVALID_HANDLE;
   }

   void Deinit()
   {
      int h[6] = {m_d1e200, m_d1e300, m_h4e200, m_h4e300, m_h1atr, m_m15atr};
      for(int i = 0; i < 6; i++) if(h[i] != INVALID_HANDLE) IndicatorRelease(h[i]);
   }

   double AtrM15() { return BufValue(m_m15atr, 1); }

   // เข็มทิศหลัก: H4 (EMA200/EMA300 + ความชัน) และ D1 ต้องไม่สวนทาง
   int MainTrend(string &why)
   {
      int h4 = TrendOf(m_h4e200, m_h4e300, PERIOD_H4);
      if(h4 == 0) { why = "H4 ไม่มีเทรนด์ชัด"; return 0; }
      if(m_c.useD1Filter)
      {
         int d1 = TrendOf(m_d1e200, m_d1e300, PERIOD_D1);
         if(d1 == -h4) { why = "D1 สวนทาง H4"; return 0; }
      }
      why = "";
      return h4;
   }

   // วิเคราะห์ H1 + M15 ตามทิศ dir ที่ H4 กำหนด
   bool Evaluate(const int dir, const double entry, const double minStop, STDASignal &s)
   {
      s.dir = 0; s.reason = "";
      double atrH1 = BufValue(m_h1atr, 1);
      double atrM15 = BufValue(m_m15atr, 1);
      if(atrH1 <= 0 || atrM15 <= 0) { s.reason = "ATR ยังไม่พร้อม"; return false; }

      //--- H1: หา impulse ล่าสุดตามทิศหลัก แล้วดูว่ามี pullback สวนทางไหม
      MqlRates h1[];
      ArraySetAsSeries(h1, true);
      if(CopyRates(m_sym, PERIOD_H1, 1, m_c.h1Bars, h1) != m_c.h1Bars) { s.reason = "H1 data"; return false; }
      int N = m_c.h1Bars;
      double impStart, impEnd;   // impulse: sell = high->low, buy = low->high
      if(dir < 0)
      {
         int iL = 0; impEnd = h1[0].low;
         for(int i = 1; i < N; i++) if(h1[i].low < impEnd) { impEnd = h1[i].low; iL = i; }
         impStart = h1[iL].high;
         for(int i = iL; i < N; i++) impStart = MathMax(impStart, h1[i].high);
      }
      else
      {
         int iH = 0; impEnd = h1[0].high;
         for(int i = 1; i < N; i++) if(h1[i].high > impEnd) { impEnd = h1[i].high; iH = i; }
         impStart = h1[iH].low;
         for(int i = iH; i < N; i++) impStart = MathMin(impStart, h1[i].low);
      }
      double range = MathAbs(impStart - impEnd);
      if(range < 1.5 * atrH1) { s.reason = "H1 ไม่มี impulse ที่ชัดพอ"; return false; }

      //--- M15: ยอดพักตัว (sell = high สุด, buy = low สุด) ต้องเข้าโซน (retrace) ของ impulse
      int M = m_c.m15Look;
      MqlRates m[];
      ArraySetAsSeries(m, true);
      if(CopyRates(m_sym, PERIOD_M15, 1, M + 4, m) != M + 4) { s.reason = "M15 data"; return false; }
      int ip = 0;
      double pb = (dir < 0) ? m[0].high : m[0].low;
      for(int i = 1; i < M; i++)
      {
         if(dir < 0 && m[i].high > pb) { pb = m[i].high; ip = i; }
         if(dir > 0 && m[i].low  < pb) { pb = m[i].low;  ip = i; }
      }
      double retrace = (dir < 0) ? (pb - impEnd) / range : (impEnd - pb) / range;
      if(retrace < m_c.minRetrace) { s.reason = "pullback ยังไม่ถึงโซน"; return false; }
      if(retrace > m_c.maxRetrace) { s.reason = "pullback ลึกเกินไป โครงสร้างพัง"; return false; }
      if(ip < 3) { s.reason = "ยอดพักตัวยังใหม่ รอให้เกิด swing"; return false; }

      //--- M15: swing หลังยอดพักตัว แล้วต้องถูกทำลาย (close ทะลุ) ครั้งแรก = จบพักตัว
      int sw = -1;
      for(int j = 3; j < ip; j++)
      {
         bool ok = true;
         for(int k = 1; k <= 2 && ok; k++)
         {
            if(dir < 0) ok = (m[j].low < m[j - k].low) && (m[j].low < m[j + k].low);
            else        ok = (m[j].high > m[j - k].high) && (m[j].high > m[j + k].high);
         }
         if(ok) { sw = j; break; }
      }
      if(sw < 0) { s.reason = "ยังไม่มี swing ให้ทำลาย"; return false; }
      double lvl = (dir < 0) ? m[sw].low : m[sw].high;
      bool brk = (dir < 0) ? (m[0].close < lvl && m[1].close >= lvl)
                           : (m[0].close > lvl && m[1].close <= lvl);
      if(!brk) { s.reason = "M15 ยังไม่ทำลายโครงสร้าง"; return false; }

      //--- SL: เหนือ/ใต้ยอดพักตัว (M15) ถ้ากว้างเกินงบ ย่อไปใช้ swing M5 ที่กระชับกว่า
      double buf = atrM15 * m_c.slBufferAtr;
      double sl = (dir < 0) ? pb + buf : pb - buf;
      if(MathAbs(entry - sl) > atrM15 * m_c.maxSLAtr)
      {
         MqlRates f[];
         ArraySetAsSeries(f, true);
         if(CopyRates(m_sym, PERIOD_M5, 1, m_c.m5SLBars, f) == m_c.m5SLBars)
         {
            double ex = (dir < 0) ? f[0].high : f[0].low;
            for(int i = 1; i < m_c.m5SLBars; i++)
               ex = (dir < 0) ? MathMax(ex, f[i].high) : MathMin(ex, f[i].low);
            sl = (dir < 0) ? ex + buf : ex - buf;
         }
      }
      double risk = (dir < 0) ? sl - entry : entry - sl;
      if(risk <= 0 || risk < minStop) { s.reason = "SL ฝั่งผิด/ใกล้เกินกว่า stops level"; return false; }
      if(risk > atrM15 * m_c.maxSLAtr) { s.reason = "SL กว้างเกินงบ ข้ามไม้นี้"; return false; }

      //--- TP1 = 1.5R, TP2 = ปลาย impulse ของ H1 (ขั้นต่ำ minTP2RR)
      double d2 = MathMax(MathAbs(entry - impEnd), risk * m_c.minTP2RR);
      s.dir = dir;
      s.sl = NormalizeDouble(sl, _Digits);
      s.tp1 = NormalizeDouble(entry + dir * risk * m_c.tp1RR, _Digits);
      s.tp2 = NormalizeDouble(entry + dir * d2, _Digits);
      s.riskDist = risk;
      s.setupTime = m[ip].time;
      s.reason = StringFormat("%s retrace=%.0f%% swing=%.*f SL=%.1fR-ATR", dir < 0 ? "SELL" : "BUY",
                              retrace * 100, _Digits, lvl, risk / atrM15);
      return true;
   }
};
