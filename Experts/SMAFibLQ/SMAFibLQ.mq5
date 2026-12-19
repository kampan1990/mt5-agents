//+------------------------------------------------------------------+
//| SMAFibLQ.mq5                                                      |
//| SMA 1440-720-55-20 + Fib 1.618 + LQ + D&S  (EA version)           |
//| Version: 1.0.0                                                    |
//|                                                                   |
//| แปลงจาก Pine Script indicator เป็น EA:                             |
//|  - เข้า Buy/Sell เมื่อแท่งปิดแตะ SMA1440/720 (ทิศตาม SMA200)       |
//|    หรือแตะ Fib Extension 161.8%                                    |
//|  - SL = swing ล่าสุด | TP = SMA20  (บังคับทุก order)               |
//|  - Lot คำนวณจาก % balance | หยุดเทรดเมื่อ Drawdown เกินกำหนด       |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"

input group "=== Risk Management ==="
input double InpRiskPercent   = 1.0;      // Risk % ของ balance ต่อไม้
input double InpMaxDrawdown   = 20.0;     // Max drawdown % จาก peak equity (0 = ปิด)
input int    InpMaxTrades     = 1;        // จำนวนไม้เปิดพร้อมกันสูงสุด
input double InpMinRR         = 0.0;      // RR ขั้นต่ำ (0 = ปิด)
input int    InpMaxSpread     = 0;        // spread สูงสุด (points, 0 = ปิด)
input int    InpCooldownBars  = 3;        // รอกี่แท่งหลังเข้าไม้ก่อนเข้าใหม่
input bool   InpResetHalt     = false;    // true = ล้างสถานะหยุดเพราะ DD แล้วเริ่มใหม่

input group "=== General ==="
input long   InpMagic         = 20260601; // Magic number
input int    InpDeviation     = 30;       // Slippage (points)
input bool   InpLogToFile     = true;

input group "=== Entry: SMA (1440 / 720 / 200 / 20) ==="
input bool   InpUseSMAEntry   = true;
input int    InpSwingSLLen    = 10;       // แท่งหา swing สำหรับ SL
input int    InpSLBufferPts   = 0;        // buffer เพิ่มจาก swing (points)

input group "=== Entry: Fib Extension 161.8% ==="
input bool   InpUseFibEntry   = true;
input int    InpFibLen        = 50;       // ระยะ swing คำนวณ Fib
input double InpFibSLATR      = 1.0;      // SL = ATR x ค่านี้ เลยจุดแตะ
input double InpFibRR         = 1.5;      // RR สำรอง เมื่อ SMA20 ไม่อยู่ฝั่งกำไร
input int    InpATRPeriod     = 14;

input group "=== Filter: Liquidity (LQ) ==="
input bool   InpUseLQ         = false;    // ต้องมี LQ sweep ก่อนเข้า
input int    InpLQPivLen      = 5;
input double InpLQTolPct      = 0.15;     // ความคลาดเคลื่อน Equal H/L (%)
input int    InpLQLookback    = 100;
input int    InpLQSweepBars   = 3;        // sweep ต้องเกิดภายในกี่แท่งล่าสุด

input group "=== Filter: Demand & Supply ==="
input bool   InpUseDS         = false;    // บล็อกเข้า Buy ในโซน Supply / Sell ในโซน Demand
input int    InpDSLookback    = 200;
input double InpDSImpulseK    = 1.8;      // ตัวคูณแรงกระชาก (ATR)

CTrade       trade;
CRiskManager risk;
CStrategy    strat;
datetime     g_lastBar   = 0;
int          g_cooldown  = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   LogInit(InpLogToFile);
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_NETTING && InpMaxTrades > 1)
      Log("คำเตือน: บัญชี Netting รวมไม้ทิศเดียวกันเป็น position เดียว");
   if(InpRiskPercent <= 0 || InpRiskPercent > 10)
   {
      Log("InpRiskPercent ต้องอยู่ระหว่าง 0-10");
      return INIT_PARAMETERS_INCORRECT;
   }

   SStratCfg c;
   c.swingSLLen = MathMax(3, InpSwingSLLen);
   c.slBufferPts = InpSLBufferPts;
   c.fibLen = MathMax(10, InpFibLen);
   c.fibSLATR = InpFibSLATR;
   c.fibRR = InpFibRR;
   c.useSMAEntry = InpUseSMAEntry;
   c.useFibEntry = InpUseFibEntry;
   c.minRR = InpMinRR;
   c.useLQ = InpUseLQ;
   c.lqPivLen = MathMax(2, InpLQPivLen);
   c.lqTolPct = InpLQTolPct;
   c.lqLookback = MathMax(20, InpLQLookback);
   c.lqSweepBars = MathMax(1, MathMin(InpLQSweepBars, c.lqPivLen));
   c.useDS = InpUseDS;
   c.dsLookback = MathMax(20, InpDSLookback);
   c.dsImpulseK = InpDSImpulseK;
   c.atrPeriod = InpATRPeriod;

   if(!strat.Init(_Symbol, _Period, c))
   {
      LogError("OnInit/strat.Init");
      return INIT_FAILED;
   }
   risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdown);
   if(InpResetHalt) { risk.ResetHalt(); Log("ล้างสถานะหยุดเทรดแล้ว (อย่าลืมตั้ง InpResetHalt=false)"); }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);

   Log(StringFormat("เริ่มทำงาน %s %s | risk=%.2f%% maxDD=%.1f%% halted=%s",
                    _Symbol, EnumToString(_Period), InpRiskPercent, InpMaxDrawdown,
                    risk.IsHalted() ? "YES" : "no"));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   strat.Deinit();
   Log("หยุดทำงาน reason=" + IntegerToString(reason));
}

//+------------------------------------------------------------------+
void CloseAll(const string why)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      ResetLastError();
      if(trade.PositionClose(t, InpDeviation))
         Log(StringFormat("ปิดไม้ #%I64u (%s)", t, why));
      else
         Log(StringFormat("ปิดไม้ #%I64u ล้มเหลว retcode=%u %s | GetLastError=%d",
                          t, trade.ResultRetcode(), trade.ResultRetcodeDescription(), GetLastError()));
   }
}

bool OpenTrade(const SSignal &sig)
{
   // SL/TP บังคับ: ไม่มี = ไม่เทรด
   if(sig.sl <= 0 || sig.tp <= 0) { Log("OpenTrade: SL/TP ไม่ถูกต้อง"); return false; }

   ENUM_ORDER_TYPE type = (sig.dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double price = (sig.dir > 0) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);

   double lot = risk.CalcLot(type, price, sig.sl);
   if(lot <= 0) return false;
   if(!risk.MarginOK(type, lot, price)) { Log("Margin ไม่พอ ข้ามสัญญาณ"); return false; }

   ResetLastError();
   bool ok = (sig.dir > 0) ? trade.Buy(lot, _Symbol, 0, sig.sl, sig.tp, sig.reason)
                           : trade.Sell(lot, _Symbol, 0, sig.sl, sig.tp, sig.reason);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
   {
      Log(StringFormat("ส่งออเดอร์ล้มเหลว retcode=%u %s | GetLastError=%d", rc,
                       trade.ResultRetcodeDescription(), GetLastError()));
      return false;
   }
   Log(StringFormat("OPEN %s lot=%.2f price=%.5f SL=%.5f TP=%.5f | %s",
                    sig.dir > 0 ? "BUY" : "SELL", lot, trade.ResultPrice(), sig.sl, sig.tp, sig.reason));
   return true;
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 1) Max drawdown: เช็กทุก tick
   double dd = 0;
   if(risk.CheckDrawdown(dd))
   {
      Log(StringFormat("MAX DRAWDOWN %.2f%% >= %.2f%% -> ปิดทุกไม้และหยุดเทรด", dd, InpMaxDrawdown));
      CloseAll("max drawdown");
   }
   if(risk.IsHalted()) return;

   // 2) ทำงานครั้งเดียวต่อแท่งใหม่ (ใช้แท่งที่ปิดแล้ว = ไม่ repaint)
   datetime bar = iTime(_Symbol, _Period, 0);
   if(bar == 0 || bar == g_lastBar) return;
   g_lastBar = bar;
   if(g_cooldown > 0) g_cooldown--;

   if(g_cooldown > 0) return;
   if(risk.CountPositions() >= InpMaxTrades) return;
   if(InpMaxSpread > 0 && SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpread) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;

   SSignal sig = strat.Evaluate(ask, bid);
   if(sig.dir == 0) return;

   if(OpenTrade(sig)) g_cooldown = InpCooldownBars;
}
//+------------------------------------------------------------------+
