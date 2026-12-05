//+------------------------------------------------------------------+
//| EMA3M1.mq5 - EMA 1440/720/55 บน M1 + Profit Lock ขั้นบันได         |
//| Version: 1.0.0                                                    |
//|                                                                   |
//| เข้า: เด้งจากกำแพง EMA720/1440 หรือย่อตาม EMA55 (รอแท่งปิดคอนเฟิร์ม)  |
//| ออก: SL/TP บังคับทุกไม้ + ล็อกกำไรเป็นขั้นบันไดตามระยะที่กราฟวิ่ง        |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"

input group "=== EMA (ใช้บน M1) ==="
input int    InpEMA55            = 55;     // EMA เส้นคุมจังหวะ
input int    InpEMA720           = 720;    // EMA กำแพงครึ่งวัน
input int    InpEMA1440          = 1440;   // EMA กำแพงใหญ่ระดับวัน

input group "=== Entry ==="
input bool   InpUseBounce        = true;   // เข้าเมื่อเด้งจากกำแพง 720/1440
input bool   InpUsePullback      = true;   // เข้าตามน้ำเมื่อย่อมาแตะ EMA55
input double InpTouchATR         = 0.30;   // ระยะ "แตะกำแพง" (x ATR)
input double InpSqueezeATR       = 1.00;   // |EMA55-EMA1440| < ค่านี้ x ATR = ไซด์เวย์ ไม่เทรด
input double InpMinGapATR        = 0.30;   // ระยะห่างขั้นต่ำระหว่างเส้นเพื่อนับว่าเรียงตัว
input int    InpATRPeriod        = 14;     // ATR period (M1)
input int    InpMaxSpreadPoints  = 50;     // ไม่เข้าถ้า spread เกินนี้ (points)
input int    InpCooldownBars     = 5;      // เว้นกี่แท่ง M1 หลังเปิดไม้ล่าสุด

input group "=== Risk ==="
input long   InpMagic            = 20260601; // Magic number
input double InpRiskPercent      = 1.0;    // ความเสี่ยงต่อไม้ (% ของ balance)
input double InpSLATR            = 1.5;    // SL = ATR x ค่านี้
input double InpTPRatio          = 3.0;    // TP = SL x ค่านี้ (บังคับมีทุกไม้)
input int    InpMaxTrades        = 1;      // จำนวนไม้สูงสุดพร้อมกัน
input double InpMaxDrawdownPct   = 20.0;   // หยุดเทรด+ปิดทุกไม้ เมื่อ drawdown จาก equity สูงสุดเกิน %
input bool   InpResetHalt        = false;  // true = ล้างสถานะหยุดเทรด/เริ่มนับ peak ใหม่ตอนเริ่ม EA
input int    InpDeviation        = 30;     // slippage (points)

input group "=== Profit Lock (ขั้นบันได) ==="
input bool   InpUseLock          = true;   // เปิดล็อกกำไร
input int    InpLockStartPts     = 300;    // เริ่มล็อกเมื่อกำไรวิ่งถึง (points)
input int    InpLockFirstPts     = 100;    // ล็อกครั้งแรกที่กำไร +points จากราคาเข้า
input int    InpLockStepPts      = 150;    // ทุกๆ ราคาวิ่งเพิ่ม (points) ...
input int    InpLockStepGainPts  = 100;    // ... เลื่อน SL ตามขึ้นอีก (points)

input group "=== Misc ==="
input bool   InpLogToFile        = true;

CTrade       trade;
CRiskManager risk;
CStrategy    strat;
datetime     g_lastBar      = 0;
datetime     g_lastEntryBar = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   LogInit(InpLogToFile);
   if(InpRiskPercent <= 0 || InpSLATR <= 0 || InpTPRatio <= 0)
   { Log("Invalid input: risk/SL/TP must be > 0 (SL/TP is mandatory)"); return INIT_PARAMETERS_INCORRECT; }
   if(InpUseLock && (InpLockStartPts <= 0 || InpLockFirstPts <= 0 || InpLockFirstPts >= InpLockStartPts ||
                     InpLockStepPts <= 0 || InpLockStepGainPts <= 0 || InpLockStepGainPts > InpLockStepPts))
   { Log("Invalid lock: ต้อง 0 < First < Start และ 0 < StepGain <= Step"); return INIT_PARAMETERS_INCORRECT; }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);

   if(!strat.Init(_Symbol, InpEMA55, InpEMA720, InpEMA1440, InpATRPeriod,
                  InpUseBounce, InpUsePullback, InpTouchATR, InpSqueezeATR, InpMinGapATR))
   { LogError("OnInit/indicators"); return INIT_FAILED; }

   risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdownPct, InpResetHalt);
   risk.InitLock(InpUseLock, InpLockStartPts, InpLockFirstPts, InpLockStepPts, InpLockStepGainPts);

   if(Bars(_Symbol, PERIOD_M1) < InpEMA1440 + 100)
      Log("WARN: ประวัติ M1 น้อยกว่า EMA1440+100 แท่ง ค่า EMA ยังไม่นิ่ง");
   if(risk.Halted())
      Log("WARN: EA อยู่ในสถานะหยุดเทรด (เกิน Max Drawdown) ตั้ง InpResetHalt=true เพื่อเริ่มใหม่");

   Log("Started " + _Symbol + " magic=" + IntegerToString(InpMagic));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason) { strat.Deinit(); Log("Stopped reason=" + IntegerToString(reason)); }

//+------------------------------------------------------------------+
int CountPositions()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) n++;
   }
   return n;
}

void CloseAll(const string why)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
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

// เลื่อน SL ล็อกกำไรเป็นขั้นบันไดทุก tick
void ManageProfitLock()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;

      bool   isBuy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);

      double newSL = risk.LockedSL(isBuy, open, sl);
      if(newSL <= 0) continue;

      if(trade.PositionModify(t, newSL, tp))
         Log("LOCK #" + IntegerToString((long)t) + (isBuy ? " BUY" : " SELL") + " SL " +
             DoubleToString(sl, _Digits) + " -> " + DoubleToString(newSL, _Digits) +
             " (open " + DoubleToString(open, _Digits) + ")");
      else
      {
         Log("LOCK FAIL #" + IntegerToString((long)t) + " retcode=" + IntegerToString(trade.ResultRetcode()) +
             " " + trade.ResultRetcodeDescription());
         LogError("ManageProfitLock");
      }
   }
}

void OpenTrade(const int sig, const string reason, const double atr)
{
   bool   isBuy  = (sig == SIG_BUY);
   double ask    = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid    = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price  = isBuy ? ask : bid;
   double slDist = MathMax(atr * InpSLATR, MinStopDistance(_Symbol) * 1.2 + (ask - bid));
   double tpDist = slDist * InpTPRatio;

   double sl = NormalizePrice(_Symbol, isBuy ? price - slDist : price + slDist);
   double tp = NormalizePrice(_Symbol, isBuy ? price + tpDist : price - tpDist);
   if(sl <= 0 || tp <= 0) { Log("SKIP: invalid SL/TP"); return; }   // กฎบังคับ SL/TP

   double lot = risk.CalcLot(MathAbs(price - sl));
   if(lot <= 0) { Log("SKIP: lot=0 (risk too small for min lot / calc failed)"); return; }
   if(!risk.MarginOK(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, lot, price)) { Log("SKIP: margin not enough"); return; }

   string cmt = "EMA3M1";
   bool ok = isBuy ? trade.Buy(lot, _Symbol, price, sl, tp, cmt)
                   : trade.Sell(lot, _Symbol, price, sl, tp, cmt);
   if(ok && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED))
   {
      g_lastEntryBar = g_lastBar;
      Log("OPEN " + (isBuy ? "BUY " : "SELL ") + DoubleToString(lot, 2) + " @" + DoubleToString(price, _Digits) +
          " SL=" + DoubleToString(sl, _Digits) + " TP=" + DoubleToString(tp, _Digits) +
          " ATR=" + DoubleToString(atr, _Digits) + " | " + reason);
   }
   else
   {
      Log("OPEN FAIL retcode=" + IntegerToString(trade.ResultRetcode()) + " " + trade.ResultRetcodeDescription());
      LogError("OpenTrade");
   }
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 1) Max Drawdown
   double dd;
   if(risk.CheckDrawdown(dd))
   {
      Log("MAX DRAWDOWN hit: " + DoubleToString(dd, 2) + "% -> close all & halt");
      CloseAll("max drawdown");
   }

   // 2) ล็อกกำไรทุก tick
   ManageProfitLock();

   // 3) หาสัญญาณเฉพาะตอนเริ่มแท่ง M1 ใหม่ (ใช้แท่งที่ปิดแล้ว)
   datetime bar = iTime(_Symbol, PERIOD_M1, 0);
   if(bar == g_lastBar) return;
   g_lastBar = bar;

   if(risk.Halted()) return;
   if(CountPositions() >= InpMaxTrades) return;
   if(g_lastEntryBar > 0 && (bar - g_lastEntryBar) / 60 < InpCooldownBars) return;
   if((int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpreadPoints) return;
   if(!SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE)) return;

   string reason;
   int sig = strat.Evaluate(reason);
   if(sig == SIG_NONE) return;
   OpenTrade(sig, reason, strat.LastATR);
}
