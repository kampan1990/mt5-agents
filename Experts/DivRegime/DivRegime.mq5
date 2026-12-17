//+------------------------------------------------------------------+
//| DivRegime.mq5                                                     |
//| DivRegime EA - Hidden Divergence Regime & Entry Filter            |
//| Version: 1.0.0                                                    |
//| Port ของ Pine Script "Divergence Regime & Entry Filter"           |
//+------------------------------------------------------------------+
#property copyright "DivRegime"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"

//--- Strategy
input group "Divergence"
input int    InpRsiLength     = 14;    // RSI length
input int    InpPivotLength   = 5;     // Pivot strength (บาร์แต่ละข้าง)
input group "Regime Filter"
input int    InpMemoryBars    = 50;    // Trend evidence memory (bars)
input int    InpFastEma       = 21;    // Fast EMA
input int    InpSlowEma       = 50;    // Slow EMA
input int    InpSlopeLookback = 5;     // Slow EMA slope lookback
input bool   InpRequireClose  = true;  // ต้องปิดเลย Fast EMA
input int    InpWarmupBars    = 1000;  // จำนวนแท่งย้อนหลังที่ replay state
//--- SL/TP (บังคับทุก order)
input group "SL / TP"
input int    InpAtrPeriod     = 14;    // ATR period
input double InpSlAtrMult     = 1.5;   // SL = ATR x
input double InpRewardRisk    = 2.0;   // TP = SL x (Reward:Risk)
//--- Risk
input group "Risk Management"
input double InpRiskPercent   = 1.0;   // Risk % ของ balance ต่อไม้
input double InpMaxDrawdown   = 20.0;  // Max drawdown % (จาก peak equity) -> หยุดเปิดไม้
input double InpDailyLossPct  = 3.0;   // ขาดทุน/วัน % (0 = ปิด)
input int    InpMaxTrades     = 1;     // Max ไม้ที่เปิดพร้อมกัน
input bool   InpCloseOnOpp    = true;  // ปิดไม้เมื่อมีสัญญาณตรงข้าม
input bool   InpCloseAllOnDD  = false; // ปิดทุกไม้เมื่อ drawdown เกิน
input double InpMaxSpreadPts  = 50;    // Spread สูงสุด (points)
input int    InpDeviation     = 20;    // Slippage (points)
input long   InpMagic         = 770501;// Magic number
input bool   InpLogToFile     = true;  // เขียน log ลงไฟล์

CTrade        g_trade;
CRiskManager  g_risk;
CDivRegime    g_strat;
datetime      g_lastBar = 0;

//--- ปิดทุกไม้ของ EA (dir: +1 ปิดเฉพาะ buy, -1 เฉพาะ sell, 0 ทั้งหมด)
void ClosePositions(const int dir, const string why)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(dir > 0 && type != POSITION_TYPE_BUY) continue;
      if(dir < 0 && type != POSITION_TYPE_SELL) continue;
      ResetLastError();
      if(g_trade.PositionClose(t))
         Log(StringFormat("CLOSE #%I64u (%s) retcode=%u", t, why, g_trade.ResultRetcode()));
      else
      {
         Log(StringFormat("CLOSE FAILED #%I64u retcode=%u %s", t, g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription()));
         LogError("ClosePositions");
      }
   }
}

//--- เปิดไม้พร้อม SL/TP บังคับ | return: true เมื่อสำเร็จ
bool OpenTrade(const ENUM_SIGNAL sig)
{
   double atr = g_strat.Atr();
   if(atr <= 0) { Log("Skip: ATR unavailable"); return false; }

   bool buy = (sig == SIGNAL_BUY);
   ENUM_ORDER_TYPE ot = buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double price = SymbolInfoDouble(_Symbol, buy ? SYMBOL_ASK : SYMBOL_BID);
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * pt;

   double slDist = MathMax(atr * InpSlAtrMult, minDist);
   double tpDist = MathMax(slDist * InpRewardRisk, minDist);
   double sl = NormPrice(_Symbol, buy ? price - slDist : price + slDist);
   double tp = NormPrice(_Symbol, buy ? price + tpDist : price - tpDist);
   if(sl <= 0 || tp <= 0) { Log("Skip: invalid SL/TP"); return false; }   // ห้ามเทรดโดยไม่มี SL/TP

   double lot = g_risk.CalculateLot(ot, price, sl);
   if(lot <= 0) return false;
   if(!g_risk.MarginOK(ot, lot, price)) { Log("Skip: not enough margin"); return false; }

   ResetLastError();
   bool ok = buy ? g_trade.Buy(lot, _Symbol, 0, sl, tp, "DivRegime")
                 : g_trade.Sell(lot, _Symbol, 0, sl, tp, "DivRegime");
   uint rc = g_trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
   {
      Log(StringFormat("OPEN FAILED %s lot=%.2f sl=%.5f tp=%.5f retcode=%u %s", buy ? "BUY" : "SELL",
                       lot, sl, tp, rc, g_trade.ResultRetcodeDescription()));
      LogError("OpenTrade");
      return false;
   }
   Log(StringFormat("OPEN %s lot=%.2f price=%.5f sl=%.5f tp=%.5f atr=%.5f", buy ? "BUY" : "SELL",
                    lot, g_trade.ResultPrice(), sl, tp, atr));
   return true;
}

int OnInit()
{
   LogInit(InpLogToFile);
   if(InpPivotLength < 2 || InpFastEma >= InpSlowEma || InpRiskPercent <= 0 || InpRiskPercent > 10 ||
      InpSlAtrMult <= 0 || InpRewardRisk <= 0 || InpMaxTrades < 1)
   {
      Log("INIT FAILED: invalid input parameters");
      return INIT_PARAMETERS_INCORRECT;
   }
   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpDeviation);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdown, InpDailyLossPct, InpMaxTrades);
   if(!g_strat.Init(_Symbol, _Period, InpRsiLength, InpPivotLength, InpMemoryBars, InpFastEma,
                    InpSlowEma, InpSlopeLookback, InpRequireClose, InpWarmupBars, InpAtrPeriod))
      return INIT_FAILED;
   g_lastBar = 0;
   Log(StringFormat("EA started %s %s risk=%.1f%% maxDD=%.1f%%", _Symbol, EnumToString(_Period), InpRiskPercent, InpMaxDrawdown));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   g_strat.Deinit();
   Log("EA stopped, reason=" + IntegerToString(reason));
}

void OnTick()
{
   g_risk.Update();

   // 1) Drawdown guard ตรวจทุก tick
   if(g_risk.IsDrawdownExceeded())
   {
      static datetime warned = 0;
      if(TimeCurrent() - warned > 3600)
      { Log(StringFormat("Max drawdown hit (%.2f%%) - trading halted", g_risk.CurrentDrawdownPct())); warned = TimeCurrent(); }
      if(InpCloseAllOnDD) ClosePositions(0, "max drawdown");
      return;
   }

   // 2) ประมวลผลเมื่อมีแท่งใหม่เท่านั้น (สัญญาณจากแท่งที่ปิดแล้ว)
   if(!IsNewBar(_Symbol, _Period, g_lastBar)) return;
   SRegime r;
   if(!g_strat.OnNewBar(r))
   {
      g_lastBar = 0;   // ข้อมูลยังไม่พร้อม ลองใหม่ tick ถัดไป
      return;
   }
   if(r.regularBull) Log("Warning: regular bullish divergence (momentum exhaustion)");
   if(r.regularBear) Log("Warning: regular bearish divergence (momentum exhaustion)");
   if(r.signal == SIGNAL_NONE) return;

   Log(StringFormat("SIGNAL %s (hidden divergence + trend structure)", r.signal == SIGNAL_BUY ? "BUY" : "SELL"));

   if(InpCloseOnOpp) ClosePositions(r.signal == SIGNAL_BUY ? -1 : +1, "opposite signal");

   // 3) Filters ก่อนส่ง order
   if(g_risk.IsDailyLossExceeded()) { Log("Skip: daily loss limit reached"); return; }
   if(!g_risk.CanOpenNewTrade())    { Log("Skip: max trades reached"); return; }
   if(SpreadPoints(_Symbol) > InpMaxSpreadPts)
   { Log(StringFormat("Skip: spread %.0f > %.0f pts", SpreadPoints(_Symbol), InpMaxSpreadPts)); return; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
   { Log("Skip: trading not allowed in terminal"); return; }

   OpenTrade(r.signal);
}
