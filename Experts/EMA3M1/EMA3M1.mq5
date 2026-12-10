//+------------------------------------------------------------------+
//| EMA3M1.mq5 - MA 1440/720/55/20/13 (SMA) หลาย TF + Dashboard        |
//| Version: 1.3.0                                                    |
//|                                                                   |
//| แต่ละ TF (M1..H4) มี MA/สัญญาณ/ตำแหน่งของตัวเอง (magic แยกตาม TF)   |
//| เข้า: ราคาเหนือ/ใต้ MA720&1440 + MA55 ชัน + ย่อใกล้ MA13 + แท่งยืนยัน |
//| ออก: SL/TP บังคับทุกไม้ + ล็อกกำไรเป็นขั้นบันไดตามระยะที่กราฟวิ่ง        |
//| วางบนกราฟ TF ไหนก็ได้ - กดปุ่ม ON/OFF ในแดชบอร์ดเพื่อเปิด/ปิดแต่ละ TF   |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.30"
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
input double InpSLATR            = 1.5;    // SL = ATR(TF นั้น) x ค่านี้
input double InpTPRatio          = 2.0;    // TP = SL x ค่านี้ (บังคับมีทุกไม้) สกัลป์ปิ้ง "ออกไว"
input int    InpMaxTradesPerTF   = 1;      // จำนวนไม้สูงสุดต่อ TF
input double InpMaxDrawdownPct   = 20.0;   // หยุดเทรด+ปิดทุกไม้ เมื่อ drawdown จาก equity สูงสุดเกิน %
input bool   InpResetHalt        = false;  // true = ล้างสถานะหยุดเทรด/เริ่มนับ peak ใหม่ตอนเริ่ม EA
input int    InpDeviation        = 30;     // slippage (points)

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
   if(InpRiskPercent <= 0 || InpSLATR <= 0 || InpTPRatio <= 0)
   { Log("Invalid input: risk/SL/TP must be > 0 (SL/TP is mandatory)"); return INIT_PARAMETERS_INCORRECT; }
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

void OpenTrade(const int slot, const int sig, const string reason, const double atr)
{
   bool   isBuy  = (sig == SIG_BUY);
   double ask    = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid    = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price  = isBuy ? ask : bid;
   double slDist = MathMax(atr * InpSLATR, MinStopDistance(_Symbol) * 1.2 + (ask - bid));
   double tpDist = slDist * InpTPRatio;

   double sl = NormalizePrice(_Symbol, isBuy ? price - slDist : price + slDist);
   double tp = NormalizePrice(_Symbol, isBuy ? price + tpDist : price - tpDist);
   if(sl <= 0 || tp <= 0) { Log("SKIP[" + g_name[slot] + "]: invalid SL/TP"); return; }   // กฎบังคับ SL/TP

   double lot = risk.CalcLot(MathAbs(price - sl));
   if(lot <= 0) { Log("SKIP[" + g_name[slot] + "]: lot=0 (risk too small for min lot / calc failed)"); return; }
   if(!risk.MarginOK(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, lot, price))
   { Log("SKIP[" + g_name[slot] + "]: margin not enough"); return; }

   trade.SetExpertMagicNumber(MagicOf(slot));
   string cmt = "EMA3M1 " + g_name[slot];
   bool ok = isBuy ? trade.Buy(lot, _Symbol, price, sl, tp, cmt)
                   : trade.Sell(lot, _Symbol, price, sl, tp, cmt);
   if(ok && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED))
   {
      g_lastEntry[slot] = g_lastBar[slot];
      Log("OPEN[" + g_name[slot] + "] " + (isBuy ? "BUY " : "SELL ") + DoubleToString(lot, 2) + " @" +
          DoubleToString(price, _Digits) + " SL=" + DoubleToString(sl, _Digits) + " TP=" + DoubleToString(tp, _Digits) +
          " ATR=" + DoubleToString(atr, _Digits) + " | " + reason);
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

void OnTimer() { RefreshDashboard(); }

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

   // 2) ล็อกกำไรทุก tick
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
