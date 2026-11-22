//+------------------------------------------------------------------+
//| TDAPro.mq5 - Top-Down Analysis (D1/H4 -> H1 -> M15)              |
//| Version: 1.0.0                                                    |
//|                                                                   |
//| 1) H4 = เข็มทิศ (EMA200/300 + ความชัน), D1 = ตัวกรองไม่ให้สวนใหญ่   |
//| 2) H1 = ราคาพักตัวสวนทาง H4 เข้าโซน (retrace ของ impulse)          |
//| 3) M15 = ราคาทำลายโครงสร้างกลับมาตามทิศ H4 -> เข้าออเดอร์          |
//| 4) SL เหนือ/ใต้ยอดพักตัว, lot จาก % balance                        |
//|    TP1 = 1.5R ปิด 50% + เลื่อน SL มาจุดเข้า, TP2 = ปลาย impulse H1 |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"

input group "=== Risk ==="
input long   InpMagic          = 20260601;  // Magic number
input double InpRiskPercent    = 1.0;       // เสี่ยงต่อไม้ (% ของ balance)
input double InpMaxDrawdown    = 20.0;      // Max drawdown % จาก equity สูงสุด -> หยุดเทรด
input double InpDailyLossPct   = 3.0;       // ขาดทุนรายวัน % (0 = ปิด)
input int    InpMaxTrades      = 2;         // จำนวนไม้เปิดพร้อมกันสูงสุด
input int    InpMaxSpread      = 0;         // spread สูงสุด (points, 0 = ไม่เช็ก)
input int    InpDeviation      = 50;        // slippage (points)
input bool   InpCloseOnMaxDD   = true;      // ถึง Max DD -> ปิดทุกไม้ด้วย

input group "=== TDA Filters ==="
input bool   InpUseD1Filter    = true;      // ใช้ D1 กรองไม่ให้สวนเทรนด์ใหญ่
input int    InpSlopeBars      = 5;         // วัดความชัน EMA200 H4/D1 กี่แท่ง
input int    InpH1Bars         = 48;        // H1 มองย้อนหลังหา impulse
input double InpMinRetrace     = 0.5;       // pullback ขั้นต่ำ = เข้าโซน (0.5 = 50%)
input double InpMaxRetrace     = 0.886;     // ลึกเกินนี้ = โครงสร้างพัง
input int    InpM15Look        = 32;        // M15 มองหายอดพักตัวย้อนหลัง (แท่ง)

input group "=== SL / TP ==="
input double InpSLBufferAtr    = 0.25;      // เผื่อ SL = ATR(M15) x ค่านี้
input double InpMaxSLAtr       = 4.0;       // SL กว้างสุด = ATR(M15) x ค่านี้ (เกิน -> ลอง M5 -> ข้าม)
input int    InpM5SLBars       = 12;        // จำนวนแท่ง M5 สำหรับ SL กระชับ
input double InpTP1RR          = 1.5;       // TP1 (R)
input double InpPartialPct     = 50.0;      // % ที่ปิดที่ TP1
input double InpTP2MinRR       = 2.5;       // TP2 ขั้นต่ำ (R)

input group "=== Session (server time) ==="
input bool   InpUseSession     = false;     // จำกัดเวลาเปิดไม้ใหม่
input int    InpStartHour      = 7;
input int    InpEndHour        = 21;

input group "=== Misc ==="
input bool   InpResetHalt      = false;     // true = ล้างสถานะหยุดเทรด (Max DD) ตอนเริ่ม
input bool   InpLogToFile      = true;

CTrade        trade;
CRiskManager  risk;
CTDAStrategy  strat;
datetime      g_lastBar = 0;
datetime      g_lastSetup = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   LogInit(InpLogToFile);
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_NETTING)
      Log("เตือน: บัญชี Netting - การเลื่อน SL/ปิดบางส่วนทำงานได้ แต่ห้ามเปิดสวนทิศ");
   if(InpRiskPercent <= 0 || InpTP1RR <= 0 || InpPartialPct < 0 || InpPartialPct >= 100)
   { Log("พารามิเตอร์ไม่ถูกต้อง"); return INIT_PARAMETERS_INCORRECT; }

   SStratCfg c;
   c.useD1Filter = InpUseD1Filter; c.slopeBars = InpSlopeBars; c.h1Bars = InpH1Bars;
   c.minRetrace = InpMinRetrace; c.maxRetrace = InpMaxRetrace; c.m15Look = InpM15Look;
   c.m5SLBars = InpM5SLBars; c.slBufferAtr = InpSLBufferAtr; c.maxSLAtr = InpMaxSLAtr;
   c.tp1RR = InpTP1RR; c.minTP2RR = InpTP2MinRR;
   if(!strat.Init(_Symbol, c)) { LogError("strategy init"); return INIT_FAILED; }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);
   risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdown, InpDailyLossPct);
   if(InpResetHalt) risk.ResetHalt();
   Log("Started " + _Symbol + " magic=" + IntegerToString(InpMagic));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason) { strat.Deinit(); }

//+------------------------------------------------------------------+
int CountPositions()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic) n++;
   }
   return n;
}

void CloseAll()
{
   for(int attempt = 0; attempt < 5; attempt++)
   {
      bool left = false;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
         ResetLastError();
         if(!trade.PositionClose(t))
         {
            left = true;
            Log(StringFormat("Close #%I64u failed: retcode=%u %s err=%d", t, trade.ResultRetcode(),
                             trade.ResultRetcodeDescription(), GetLastError()));
         }
      }
      if(!left) return;
      Sleep(300);
   }
}

//+------------------------------------------------------------------+
void OnTick()
{
   double dd;
   if(risk.CheckMaxDrawdown(dd))
   {
      if(InpCloseOnMaxDD && CountPositions() > 0)
      {
         Log(StringFormat("MAX DRAWDOWN %.2f%% -> ปิดทุกไม้และหยุดเทรด", dd));
         CloseAll();
      }
      return;
   }

   ManagePositions();

   if(!IsNewBar(_Symbol, PERIOD_M15, g_lastBar)) return;   // วิเคราะห์เมื่อ M15 ปิดแท่ง
   TryEnter();
}

//+------------------------------------------------------------------+
//| หาสัญญาณและเปิดออเดอร์                                            |
//+------------------------------------------------------------------+
void TryEnter()
{
   if(CountPositions() >= InpMaxTrades) return;
   double pnl;
   if(risk.DailyLossHit(pnl)) { Log(StringFormat("Daily loss limit hit pnl=%.2f", pnl)); return; }
   if(InpUseSession)
   {
      MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
      if(dt.hour < InpStartHour || dt.hour >= InpEndHour) return;
   }
   if(!risk.SpreadOK(InpMaxSpread)) return;

   string why;
   int dir = strat.MainTrend(why);
   if(dir == 0) return;   // ไม่มีเทรนด์ชัด = ไม่เทรด

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price = dir > 0 ? ask : bid;
   double minStop = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + SymbolInfoInteger(_Symbol, SYMBOL_SPREAD)) * _Point;

   STDASignal s;
   if(!strat.Evaluate(dir, price, minStop, s)) return;
   if(s.setupTime == g_lastSetup) return;   // เข้า setup เดิมไปแล้ว

   if(s.sl <= 0 || s.tp2 <= 0) { Log("Invalid SL/TP"); return; }   // กฎบังคับ: ต้องมี SL/TP
   double lot = risk.LotForRisk(s.riskDist);
   if(lot <= 0) { Log("Skip: lot ขั้นต่ำเสี่ยงเกิน " + DoubleToString(InpRiskPercent, 2) + "% (SL กว้างไป)"); return; }
   ENUM_ORDER_TYPE type = dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!risk.MarginOK(type, lot, price)) { Log("Skip: margin ไม่พอ"); return; }

   ResetLastError();
   bool ok = (dir > 0) ? trade.Buy(lot, _Symbol, 0, s.sl, s.tp2, "TDAPro")
                       : trade.Sell(lot, _Symbol, 0, s.sl, s.tp2, "TDAPro");
   if(!ok)
   {
      Log(StringFormat("Open %s FAILED retcode=%u %s err=%d", dir > 0 ? "BUY" : "SELL", trade.ResultRetcode(),
                       trade.ResultRetcodeDescription(), GetLastError()));
      return;
   }
   g_lastSetup = s.setupTime;
   // เก็บระยะเสี่ยงตั้งต้น (1R) ของ position ไว้ใช้คำนวณ TP1 หลังเลื่อน SL
   ulong deal = trade.ResultDeal();
   if(deal > 0 && HistoryDealSelect(deal))
   {
      ulong pid = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      GlobalVariableSet(RKey(pid), s.riskDist);
   }
   Log(StringFormat("Open %s lot=%.2f price=%.*f SL=%.*f TP1=%.*f TP2=%.*f | %s", dir > 0 ? "BUY" : "SELL",
                    lot, _Digits, trade.ResultPrice(), _Digits, s.sl, _Digits, s.tp1, _Digits, s.tp2, s.reason));
}

string RKey(const ulong ticket) { return "TDA_R_" + IntegerToString(InpMagic) + "_" + IntegerToString((long)ticket); }

//+------------------------------------------------------------------+
//| ถึง 1.5R -> ปิดบางส่วน + เลื่อน SL มาจุดเข้า (ไม้ที่เหลือวิ่งหา TP2)  |
//+------------------------------------------------------------------+
void ManagePositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      bool buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      double tp = PositionGetDouble(POSITION_TP);
      double vol = PositionGetDouble(POSITION_VOLUME);
      bool atBE = buy ? (sl >= open - _Point / 2) : (sl > 0 && sl <= open + _Point / 2);
      if(atBE) continue;   // ทำ TP1 ไปแล้ว

      string k = RKey(t);
      if(!GlobalVariableCheck(k)) { if(sl > 0) GlobalVariableSet(k, MathAbs(open - sl)); else continue; }
      double R = GlobalVariableGet(k);
      double px = buy ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double moved = buy ? px - open : open - px;
      if(moved < R * InpTP1RR) continue;

      double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double closeVol = FloorVolume(_Symbol, vol * InpPartialPct / 100.0);
      if(InpPartialPct > 0 && closeVol >= vmin && vol - closeVol >= vmin)
      {
         ResetLastError();
         if(!trade.PositionClosePartial(t, closeVol))
         {
            Log(StringFormat("Partial close #%I64u FAILED retcode=%u %s err=%d", t, trade.ResultRetcode(),
                             trade.ResultRetcodeDescription(), GetLastError()));
            continue;
         }
         Log(StringFormat("TP1 #%I64u ปิดบางส่วน %.2f lot ที่ %.*f", t, closeVol, _Digits, px));
      }
      ResetLastError();
      if(!trade.PositionModify(t, NormalizeDouble(open, _Digits), tp))
         Log(StringFormat("Move SL to BE #%I64u FAILED retcode=%u %s err=%d", t, trade.ResultRetcode(),
                          trade.ResultRetcodeDescription(), GetLastError()));
      else
         Log(StringFormat("#%I64u เลื่อน SL มาจุดเข้า %.*f", t, _Digits, open));
   }
}
//+------------------------------------------------------------------+
