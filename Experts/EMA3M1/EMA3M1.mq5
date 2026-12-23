//+------------------------------------------------------------------+
//| EMA3M1.mq5 - MA 1440/720/55/20/13 (SMA) หลาย TF + Dashboard        |
//| Version: 1.4.0                                                    |
//|                                                                   |
//| แต่ละ TF (M1..H4) มี MA/สัญญาณ/ตำแหน่งของตัวเอง (magic แยกตาม TF)   |
//| เข้า: ราคาเหนือ/ใต้ MA720&1440 + MA55 ชัน + ย่อใกล้ MA13 + แท่งยืนยัน |
//| ออก: SL ใต้ Swing + TP 3 ขั้น (ปิดบางส่วน) + ล็อกกำไรขั้นบันได          |
//| วางบนกราฟ TF ไหนก็ได้ - กดปุ่ม ON/OFF ในแดชบอร์ดเพื่อเปิด/ปิดแต่ละ TF   |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.40"
#property strict

#include <Trade\Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"
#include "Dashboard.mqh"

#define TF_COUNT 6

input group "=== Timeframes ที่ให้เทรด (กดสลับได้ในแดชบอร์ด) ==="
input bool   InpUseM1            = true;   // M1
input bool   InpUseM5            = true;   // M5
input bool   InpUseM15           = true;   // M15
input bool   InpUseM30           = false;  // M30
input bool   InpUseH1            = false;  // H1
input bool   InpUseH4            = false;  // H4
input int    InpMaxTotalTrades   = 3;      // จำนวนไม้รวมสูงสุดทุก TF

enum ENUM_PB_LINE { PB_MA13 = 13, PB_MA20 = 20, PB_MA55 = 55 };
enum ENUM_SL_MODE { SL_SWING = 0, SL_ATR = 1 };
enum ENUM_TP_MODE { TP_WALLS = 0, TP_RR = 1 };

input group "=== Moving Average 5 เส้น (ตามคู่มือ 5-SMA, ใช้กับทุก TF) ==="
input ENUM_MA_METHOD InpMAMethod = MODE_SMA; // วิธี MA (SMA ตามคู่มือ, Applied = Close)
input int    InpMA1440           = 1440;   // MA หลัก (รอบ 24 ชม. บน M1) - ขาว/ดำ หนา
input int    InpMA720            = 720;    // MA กึ่งหลัก (รอบ 12 ชม.) - ม่วง หนา
input int    InpMA55             = 55;     // MA แนวโน้มปานกลาง - น้ำเงิน
input int    InpMA20             = 20;     // MA โมเมนตัมระยะสั้น - เหลือง
input int    InpMA13             = 13;     // MA Fast trigger / Pullback line - แดง
input ENUM_PB_LINE InpPullbackLine = PB_MA13; // เส้นที่รอราคาย่อมาแตะก่อนเข้า
input bool   InpRequireMomentum  = true;   // BUY ต้อง MA20>MA55 / SELL ต้อง MA20<MA55

input group "=== Entry (ตามภาพกลยุทธ์) ==="
input bool   InpUseRebound       = true;   // Rebound: ดีดตัดกลับเหนือ/ใต้ MA55 + แท่งกลับตัว (ภาพ XAUUSD M15)
input double InpReboundDepthATR  = 1.00;   // ก่อนดีด ราคา(swing)ต้องห่าง MA55 อย่างน้อย x ATR
input int    InpSwingBars        = 30;     // ย้อนหลังกี่แท่งเพื่อหา Swing Low/High (Rebound + SL)
input bool   InpUsePullback      = true;   // BUY/SELL: ย่อใกล้เส้น Pullback + แท่งยืนยัน (เหนือ/ใต้ 720&1440, 55 ชัน)
input bool   InpUseBounce        = false;  // (เสริม) เข้าเมื่อเด้งจากกำแพง 720/1440 ตามโพสต์
input double InpNearATR          = 0.30;   // ย่อ "ใกล้" เส้น Pullback = ไส้เทียนอยู่ใน ±ค่านี้ x ATR
input double InpMaxChaseATR      = 1.00;   // ไม่ไล่ราคา: ปิดห่างเส้น Pullback เกินนี้ x ATR = ไม่เข้า
input int    InpSlopeBars        = 5;      // ดูความชัน MA55 ย้อนหลังกี่แท่ง
input double InpSlopeMinATR      = 0.05;   // MA55 ต้องขยับอย่างน้อยค่านี้ x ATR (ใน SlopeBars)
input double InpSqueezeATR       = 1.00;   // NO TRADE: 3 เส้นพันกัน (max-min < ค่านี้ x ATR)
input int    InpChopBars         = 10;     // NO TRADE: ตรวจการแกว่งย้อนหลังกี่แท่ง
input int    InpChopMaxCross     = 3;      // ... ปิดตัดข้าม MA55 เกินกี่ครั้ง = แกว่ง
input double InpTouchATR         = 0.30;   // (bounce) ระยะ "แตะกำแพง" x ATR
input int    InpATRPeriod        = 14;     // ATR period
input int    InpMaxSpreadPoints  = 50;     // ไม่เข้าถ้า spread เกินนี้ (points)
input int    InpCooldownBars     = 5;      // เว้นกี่แท่ง (ของ TF นั้น) หลังเปิดไม้ล่าสุด

input group "=== Risk ==="
input long   InpMagic            = 20260601; // Magic ฐาน (แต่ละ TF = ฐาน + 0..5)
input double InpRiskPercent      = 1.0;    // ความเสี่ยงต่อไม้ (% ของ balance)
input int    InpMaxTradesPerTF   = 1;      // จำนวนไม้สูงสุดต่อ TF
input double InpMaxDrawdownPct   = 20.0;   // หยุดเทรด+ปิดทุกไม้ เมื่อ drawdown จาก equity สูงสุดเกิน %
input bool   InpResetHalt        = false;  // true = ล้างสถานะหยุดเทรด/เริ่มนับ peak ใหม่ตอนเริ่ม EA
input int    InpDeviation        = 30;     // slippage (points)

input group "=== Stop Loss ==="
input ENUM_SL_MODE InpSLMode     = SL_SWING; // SL_SWING = ใต้ Swing Low (BUY) / เหนือ Swing High (SELL)
input double InpSLBufferATR      = 0.20;   // เผื่อใต้/เหนือ swing อีก x ATR
input double InpMinSLATR         = 0.50;   // SL ต้องห่างอย่างน้อย x ATR (swing ใกล้เกินจะถูกขยาย)
input double InpMaxSLATR         = 8.00;   // SL ไกลเกิน x ATR = ไม่เข้า (ความเสี่ยง/ไม้ไม่คุ้ม)
input double InpSLATR            = 1.5;    // (โหมด SL_ATR) SL = ATR x ค่านี้

input group "=== Take Profit 3 ขั้น ==="
input ENUM_TP_MODE InpTPMode     = TP_WALLS; // TP_WALLS = ไปที่กำแพง MA720/1440, TP_RR = ตามค่า R
input double InpTPBufferATR      = 0.50;   // วาง TP ก่อนถึงกำแพง x ATR
input double InpFallbackR1       = 1.0;    // (TP_RR หรือไม่มีกำแพงข้างหน้า) TP1 = SL x ค่านี้
input double InpFallbackR2       = 2.0;    // TP2 = SL x ค่านี้
input double InpFallbackR3       = 3.0;    // TP3 (เป้าสุดท้าย, ตั้งเป็น TP ของ order) = SL x ค่านี้
input double InpMinRR            = 1.5;    // R:R ของ TP3 ต่ำกว่านี้ = ไม่เข้า
input double InpTP1Percent       = 40;     // ปิดบางส่วนที่ TP1 (% ของ lot เริ่มต้น, 0 = ไม่ปิด)
input double InpTP2Percent       = 30;     // ปิดบางส่วนที่ TP2 (ที่เหลือวิ่งไป TP3)
input bool   InpBEAfterTP1       = true;   // ถึง TP1 แล้วเลื่อน SL มาที่ราคาเข้า (กันขาดทุน)

input group "=== Profit Lock (ขั้นบันได) ==="
input bool   InpUseLock          = true;   // เปิดล็อกกำไร
input int    InpLockStartPts     = 300;    // เริ่มล็อกเมื่อกำไรวิ่งถึง (points) [ค่าฐานของ M1]
input int    InpLockFirstPts     = 100;    // ล็อกครั้งแรกที่กำไร +points จากราคาเข้า
input int    InpLockStepPts      = 150;    // ทุกๆ ราคาวิ่งเพิ่ม (points) ...
input int    InpLockStepGainPts  = 100;    // ... เลื่อน SL ตามขึ้นอีก (points)
input bool   InpLockScaleByTF    = true;   // คูณระยะล็อกด้วย sqrt(นาทีของ TF) (M5 x2.2, H1 x7.7 ...)

input group "=== Misc ==="
input bool   InpLogToFile        = true;
input bool   InpShowDashboard    = true;   // แสดงแดชบอร์ดบนกราฟ

CTrade       trade;
CRiskManager risk;
CDashboard   dash;
CStrategy    g_strat[TF_COUNT];

ENUM_TIMEFRAMES g_tf[TF_COUNT]    = {PERIOD_M1, PERIOD_M5, PERIOD_M15, PERIOD_M30, PERIOD_H1, PERIOD_H4};
string          g_name[TF_COUNT]  = {"M1", "M5", "M15", "M30", "H1", "H4"};
bool            g_on[TF_COUNT];
double          g_scale[TF_COUNT];
datetime        g_lastBar[TF_COUNT];
datetime        g_lastEntry[TF_COUNT];
string          g_sig[TF_COUNT];
double          g_dd = 0;

//+------------------------------------------------------------------+
void RefreshDashboard();
long MagicOf(const int i) { return InpMagic + i; }

// index ของ TF จาก magic ของตำแหน่ง (-1 = ไม่ใช่ของ EA นี้)
int SlotOfMagic(const long magic)
{
   long k = magic - InpMagic;
   return (k >= 0 && k < TF_COUNT) ? (int)k : -1;
}

//+------------------------------------------------------------------+
int OnInit()
{
   LogInit(InpLogToFile);
   if(InpRiskPercent <= 0 || InpSLATR <= 0 || InpMinRR <= 0 || InpSwingBars < 3 ||
      InpTP1Percent < 0 || InpTP2Percent < 0 || InpTP1Percent + InpTP2Percent >= 100)
   { Log("Invalid input: risk/SL/RR ต้อง > 0, SwingBars>=3, TP1%+TP2% < 100 (SL/TP is mandatory)"); return INIT_PARAMETERS_INCORRECT; }
   if(InpUseLock && (InpLockStartPts <= 0 || InpLockFirstPts <= 0 || InpLockFirstPts >= InpLockStartPts ||
                     InpLockStepPts <= 0 || InpLockStepGainPts <= 0 || InpLockStepGainPts > InpLockStepPts))
   { Log("Invalid lock: ต้อง 0 < First < Start และ 0 < StepGain <= Step"); return INIT_PARAMETERS_INCORRECT; }

   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);

   StratCfg cfg;
   cfg.usePullback = InpUsePullback; cfg.useBounce = InpUseBounce;
   cfg.nearATR = InpNearATR; cfg.maxChaseATR = InpMaxChaseATR;
   cfg.slopeBars = MathMax(1, InpSlopeBars); cfg.slopeMinATR = InpSlopeMinATR;
   cfg.squeezeATR = InpSqueezeATR;
   cfg.chopBars = MathMax(2, InpChopBars); cfg.chopMaxCross = InpChopMaxCross;
   cfg.touchATR = InpTouchATR;
   cfg.useRebound = InpUseRebound; cfg.reboundDepthATR = InpReboundDepthATR; cfg.swingBars = InpSwingBars;
   cfg.pbLine = (int)InpPullbackLine; cfg.needMomentum = InpRequireMomentum;
   bool use[TF_COUNT] = {InpUseM1, InpUseM5, InpUseM15, InpUseM30, InpUseH1, InpUseH4};
   for(int i = 0; i < TF_COUNT; i++)
   {
      g_on[i] = use[i];
      g_lastBar[i] = 0; g_lastEntry[i] = 0; g_sig[i] = "-";
      g_scale[i] = InpLockScaleByTF ? MathSqrt((double)PeriodSeconds(g_tf[i]) / 60.0) : 1.0;
      if(!g_strat[i].Init(_Symbol, g_tf[i], InpMA55, InpMA720, InpMA1440, InpMA20, InpMA13, InpMAMethod, InpATRPeriod, cfg))
      { LogError("OnInit/indicators " + g_name[i]); return INIT_FAILED; }
      if(g_on[i] && Bars(_Symbol, g_tf[i]) < InpMA1440 + 100)
         Log("WARN: ประวัติ " + g_name[i] + " น้อยกว่า MA" + IntegerToString(InpMA1440) + "+100 แท่ง -> เลื่อนดูกราฟย้อนหลัง/ดาวน์โหลดประวัติให้ครบ");
   }

   risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdownPct, InpResetHalt);
   risk.InitLock(InpUseLock, InpLockStartPts, InpLockFirstPts, InpLockStepPts, InpLockStepGainPts);
   if(risk.Halted())
      Log("WARN: EA อยู่ในสถานะหยุดเทรด (เกิน Max Drawdown) ตั้ง InpResetHalt=true เพื่อเริ่มใหม่");

   if(InpShowDashboard) { dash.Init(TF_COUNT, _Digits); RefreshDashboard(); }
   EventSetTimer(1);
   Log("Started " + _Symbol + " base magic=" + IntegerToString(InpMagic));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   for(int i = 0; i < TF_COUNT; i++) g_strat[i].Deinit();
   if(InpShowDashboard) dash.Destroy();
   Log("Stopped reason=" + IntegerToString(reason));
}

//+------------------------------------------------------------------+
int CountPositions(const int slot = -1)
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int s = SlotOfMagic(PositionGetInteger(POSITION_MAGIC));
      if(s < 0) continue;
      if(slot < 0 || s == slot) n++;
   }
   return n;
}

void CloseAll(const string why)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(SlotOfMagic(PositionGetInteger(POSITION_MAGIC)) < 0) continue;
      if(trade.PositionClose(t))
         Log("CLOSE #" + IntegerToString((long)t) + " (" + why + ")");
      else
      {
         Log("CLOSE FAIL #" + IntegerToString((long)t) + " retcode=" + IntegerToString(trade.ResultRetcode()) +
             " " + trade.ResultRetcodeDescription());
         LogError("CloseAll");
      }
   }
}

// เลื่อน SL ล็อกกำไรเป็นขั้นบันไดทุก tick (ทำต่อแม้ปิด TF นั้นใน dashboard แล้ว)
void ManageProfitLock()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int s = SlotOfMagic(PositionGetInteger(POSITION_MAGIC));
      if(s < 0) continue;

      bool   isBuy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);

      double newSL = risk.LockedSL(isBuy, open, sl, g_scale[s]);
      if(newSL <= 0) continue;

      if(trade.PositionModify(t, newSL, tp))
         Log("LOCK[" + g_name[s] + "] #" + IntegerToString((long)t) + (isBuy ? " BUY" : " SELL") + " SL " +
             DoubleToString(sl, _Digits) + " -> " + DoubleToString(newSL, _Digits) +
             " (open " + DoubleToString(open, _Digits) + ")");
      else
      {
         Log("LOCK FAIL[" + g_name[s] + "] #" + IntegerToString((long)t) + " retcode=" +
             IntegerToString(trade.ResultRetcode()) + " " + trade.ResultRetcodeDescription());
         LogError("ManageProfitLock");
      }
   }
}

// ---------- แผน SL / TP 3 ขั้น ----------
bool BuildPlan(const int slot, const bool isBuy, const double price, const double atr,
               double &sl, double &tp1, double &tp2, double &tp3, string &why)
{
   double dirS   = isBuy ? 1.0 : -1.0;
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minD   = MathMax(InpMinSLATR * atr, MinStopDistance(_Symbol) * 1.2 + spread);

   // --- SL ---
   double slDist;
   if(InpSLMode == SL_SWING)
   {
      double sw = isBuy ? g_strat[slot].SwingLow() : g_strat[slot].SwingHigh();
      if(sw <= 0) { why = "no swing"; return false; }
      double slP = isBuy ? sw - InpSLBufferATR * atr : sw + InpSLBufferATR * atr;
      slDist = (price - slP) * dirS;
      if(slDist < minD) slDist = minD;            // swing ใกล้เกิน -> ขยายให้ห่างพอ
   }
   else slDist = MathMax(atr * InpSLATR, minD);
   if(slDist > InpMaxSLATR * atr)
   { why = "SL ไกลเกิน " + DoubleToString(slDist / atr, 1) + " ATR"; return false; }
   sl = NormalizePrice(_Symbol, price - dirS * slDist);

   // --- TP1/TP2/TP3 ---
   double t1 = 0, t2 = 0, t3 = 0;
   bool haveWalls = false;
   if(InpTPMode == TP_WALLS)
   {
      double w[2]; w[0] = g_strat[slot].E720; w[1] = g_strat[slot].E1440;
      double ahead[2]; int n = 0;
      for(int i = 0; i < 2; i++)
      {
         double tgt = w[i] - dirS * InpTPBufferATR * atr;       // วางก่อนถึงกำแพง
         if((tgt - price) * dirS >= 0.5 * slDist) ahead[n++] = tgt;
      }
      if(n == 2)
      {
         if((ahead[0] - price) * dirS > (ahead[1] - price) * dirS) { double x = ahead[0]; ahead[0] = ahead[1]; ahead[1] = x; }
         t2 = ahead[0]; t3 = ahead[1]; t1 = price + (t2 - price) / 2.0; haveWalls = true;
      }
      else if(n == 1)
      {
         t3 = ahead[0]; t2 = price + (t3 - price) * 0.66; t1 = price + (t3 - price) * 0.33; haveWalls = true;
      }
   }
   if(!haveWalls)
   {
      t1 = price + dirS * slDist * InpFallbackR1;
      t2 = price + dirS * slDist * InpFallbackR2;
      t3 = price + dirS * slDist * InpFallbackR3;
   }
   tp1 = NormalizePrice(_Symbol, t1); tp2 = NormalizePrice(_Symbol, t2); tp3 = NormalizePrice(_Symbol, t3);

   double rr3 = ((tp3 - price) * dirS) / slDist;
   if(rr3 < InpMinRR)
   { why = "R:R TP3 = " + DoubleToString(rr3, 2) + " < " + DoubleToString(InpMinRR, 2); return false; }
   why = (haveWalls ? "targets=walls" : "targets=R") + " R:R(TP3)=" + DoubleToString(rr3, 2);
   return true;
}

string PosKey(const ulong id, const string f) { return "E3P_" + IntegerToString((long)id) + "_" + f; }

// ผูกแผน TP1/TP2/lot เริ่มต้นกับตำแหน่งที่เพิ่งเปิด (เก็บใน GlobalVariable เพื่อรอดการรีสตาร์ท)
void RegisterPlan(const int slot, const double tp1, const double tp2)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicOf(slot)) continue;
      ulong id = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(GlobalVariableCheck(PosKey(id, "v"))) continue;
      GlobalVariableSet(PosKey(id, "v"),  PositionGetDouble(POSITION_VOLUME));
      GlobalVariableSet(PosKey(id, "t1"), tp1);
      GlobalVariableSet(PosKey(id, "t2"), tp2);
      GlobalVariableSet(PosKey(id, "s"),  0);
      return;
   }
}

// ปิดบางส่วนที่ TP1/TP2 และเลื่อน SL มาที่ราคาเข้าหลัง TP1
void ManagePartials()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      int slot = SlotOfMagic(magic);
      if(slot < 0) continue;
      ulong id = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(!GlobalVariableCheck(PosKey(id, "v"))) continue;

      bool   isBuy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double cur   = SymbolInfoDouble(_Symbol, isBuy ? SYMBOL_BID : SYMBOL_ASK);
      int    stage = (int)GlobalVariableGet(PosKey(id, "s"));
      double initV = GlobalVariableGet(PosKey(id, "v"));
      double vmin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

      for(int st = 1; st <= 2; st++)
      {
         if(stage >= st) continue;
         double tp  = GlobalVariableGet(PosKey(id, st == 1 ? "t1" : "t2"));
         double pct = (st == 1) ? InpTP1Percent : InpTP2Percent;
         bool hit = isBuy ? (cur >= tp) : (cur <= tp);
         if(tp <= 0 || !hit) break;                       // ต้องถึง TP1 ก่อน TP2

         double want = initV * pct / 100.0;
         double have = PositionGetDouble(POSITION_VOLUME);
         double vol  = NormalizeVolume(_Symbol, want);
         if(pct <= 0 || want < vmin || have - vol < vmin - 1e-9)
            Log("PARTIAL skip TP" + IntegerToString(st) + " #" + IntegerToString((long)id) + " (lot เล็กเกินแบ่งปิด)");
         else
         {
            trade.SetExpertMagicNumber(magic);
            if(trade.PositionClosePartial(t, vol))
               Log("TP" + IntegerToString(st) + "[" + g_name[slot] + "] #" + IntegerToString((long)id) + " ปิดบางส่วน " +
                   DoubleToString(vol, 2) + " lot @" + DoubleToString(cur, _Digits));
            else
            {
               Log("PARTIAL FAIL TP" + IntegerToString(st) + " retcode=" + IntegerToString(trade.ResultRetcode()) +
                   " " + trade.ResultRetcodeDescription());
               LogError("ManagePartials");
               break;                                     // ลองใหม่ tick ถัดไป ไม่ขยับ stage
            }
         }
         stage = st;
         GlobalVariableSet(PosKey(id, "s"), stage);

         if(st == 1 && InpBEAfterTP1 && PositionSelectByTicket(t))
         {
            double open = PositionGetDouble(POSITION_PRICE_OPEN), sl = PositionGetDouble(POSITION_SL);
            double be = NormalizePrice(_Symbol, open);
            bool better = (sl <= 0) || (isBuy ? be > sl : be < sl);
            if(better && (isBuy ? be < cur : be > cur))
            {
               if(trade.PositionModify(t, be, PositionGetDouble(POSITION_TP)))
                  Log("BE[" + g_name[slot] + "] #" + IntegerToString((long)id) + " SL -> " + DoubleToString(be, _Digits));
               else LogError("ManagePartials/BE");
            }
         }
         if(!PositionSelectByTicket(t)) break;
      }
   }
}

// ลบ GlobalVariable ของตำแหน่งที่ปิดไปแล้ว
void CleanupPlans()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string n = GlobalVariableName(i);
      if(StringFind(n, "E3P_") != 0) continue;
      int p2 = StringFind(n, "_", 4);
      if(p2 < 0) continue;
      ulong id = (ulong)StringToInteger(StringSubstr(n, 4, p2 - 4));
      if(!PositionSelectByTicket(id)) GlobalVariableDel(n);
   }
}

void OpenTrade(const int slot, const int sig, const string reason, const double atr)
{
   bool   isBuy  = (sig == SIG_BUY);
   double price  = SymbolInfoDouble(_Symbol, isBuy ? SYMBOL_ASK : SYMBOL_BID);

   double sl, tp1, tp2, tp3; string why;
   if(!BuildPlan(slot, isBuy, price, atr, sl, tp1, tp2, tp3, why))
   { Log("SKIP[" + g_name[slot] + "] " + reason + " | " + why); return; }
   if(sl <= 0 || tp3 <= 0) { Log("SKIP[" + g_name[slot] + "]: invalid SL/TP"); return; }   // กฎบังคับ SL/TP

   double lot = risk.CalcLot(MathAbs(price - sl));
   if(lot <= 0) { Log("SKIP[" + g_name[slot] + "]: lot=0 (risk too small for min lot / calc failed)"); return; }
   if(!risk.MarginOK(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, lot, price))
   { Log("SKIP[" + g_name[slot] + "]: margin not enough"); return; }

   trade.SetExpertMagicNumber(MagicOf(slot));
   string cmt = "EMA3M1 " + g_name[slot];
   bool ok = isBuy ? trade.Buy(lot, _Symbol, price, sl, tp3, cmt)
                   : trade.Sell(lot, _Symbol, price, sl, tp3, cmt);
   if(ok && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED))
   {
      g_lastEntry[slot] = g_lastBar[slot];
      RegisterPlan(slot, tp1, tp2);
      Log("OPEN[" + g_name[slot] + "] " + (isBuy ? "BUY " : "SELL ") + DoubleToString(lot, 2) + " @" +
          DoubleToString(price, _Digits) + " SL=" + DoubleToString(sl, _Digits) +
          " TP1=" + DoubleToString(tp1, _Digits) + " TP2=" + DoubleToString(tp2, _Digits) +
          " TP3=" + DoubleToString(tp3, _Digits) + " ATR=" + DoubleToString(atr, _Digits) +
          " | " + reason + " | " + why);
   }
   else
   {
      Log("OPEN FAIL[" + g_name[slot] + "] retcode=" + IntegerToString(trade.ResultRetcode()) + " " +
          trade.ResultRetcodeDescription());
      LogError("OpenTrade");
   }
}

//+------------------------------------------------------------------+
void RefreshDashboard()
{
   if(!InpShowDashboard) return;
   DashRow rows[];
   ArrayResize(rows, TF_COUNT);
   for(int i = 0; i < TF_COUNT; i++)
   {
      g_strat[i].Refresh();
      rows[i].tf = g_name[i];
      rows[i].on = g_on[i];
      rows[i].ready = g_strat[i].Ready;
      rows[i].e55 = g_strat[i].E55; rows[i].e720 = g_strat[i].E720; rows[i].e1440 = g_strat[i].E1440;
      rows[i].trend = g_strat[i].Trend; rows[i].squeeze = g_strat[i].Squeeze || g_strat[i].Choppy;
      rows[i].sig = g_sig[i];
      rows[i].pos = 0; rows[i].pl = 0;
   }
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong t = PositionGetTicket(p);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int s = SlotOfMagic(PositionGetInteger(POSITION_MAGIC));
      if(s < 0) continue;
      rows[s].pos++;
      rows[s].pl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   dash.Update(rows, AccountInfoDouble(ACCOUNT_EQUITY), g_dd, InpMaxDrawdownPct, risk.Halted());
}

void OnTimer() { CleanupPlans(); RefreshDashboard(); }

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(!InpShowDashboard || id != CHARTEVENT_OBJECT_CLICK) return;
   int r = dash.ClickedRow(sparam);
   if(r < 0 || r >= TF_COUNT) return;
   g_on[r] = !g_on[r];
   Log("Dashboard: " + g_name[r] + (g_on[r] ? " ON" : " OFF (ไม้ที่ค้างยังถูกดูแลล็อกกำไร/SL/TP ต่อ)"));
   RefreshDashboard();
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 1) Max Drawdown (รวมทุก TF)
   if(risk.CheckDrawdown(g_dd))
   {
      Log("MAX DRAWDOWN hit: " + DoubleToString(g_dd, 2) + "% -> close all & halt");
      CloseAll("max drawdown");
   }

   // 2) ปิดบางส่วนที่ TP1/TP2 + ล็อกกำไรทุก tick
   ManagePartials();
   ManageProfitLock();

   // 3) แต่ละ TF: ประเมินสัญญาณตอนเริ่มแท่งใหม่ของ TF นั้น (ใช้แท่งที่ปิดแล้ว)
   for(int i = 0; i < TF_COUNT; i++)
   {
      datetime bar = iTime(_Symbol, g_tf[i], 0);
      if(bar == 0 || bar == g_lastBar[i]) continue;
      g_lastBar[i] = bar;

      string reason;
      int sig = g_strat[i].Evaluate(reason);
      g_sig[i] = (reason == "") ? "-" : StringSubstr(reason, 0, 26);
      if(sig == SIG_NONE) continue;

      if(!g_on[i] || risk.Halted()) continue;
      if(CountPositions(i) >= InpMaxTradesPerTF) continue;
      if(CountPositions() >= InpMaxTotalTrades) continue;
      if(g_lastEntry[i] > 0 && (bar - g_lastEntry[i]) / PeriodSeconds(g_tf[i]) < InpCooldownBars) continue;
      if((int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpreadPoints) continue;
      if(!SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE)) continue;

      OpenTrade(i, sig, reason, g_strat[i].LastATR);
   }
}
