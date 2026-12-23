//+------------------------------------------------------------------+
//| RangeBreakout.mq5 - Range Breakout EA v1.06                       |
//| กรอบจากแท่ง M1 -> รอแท่ง BreakoutTF ปิดนอกกรอบ -> เทรด 1 ครั้ง/รอบ      |
//+------------------------------------------------------------------+
#property strict
#property version   "1.06"

#define EA_VERSION "1.06"

#include <Trade/Trade.mqh>

enum ENUM_TP_MODE
{
   TP_RANGE_SIZE = 0,   // ขอบกรอบ + ความกว้างกรอบ (แบบ v1.05)
   TP_RR         = 1    // ระยะ SL x RewardRatio
};

input group "=== Session (server time) ==="
input int RangeStartHour  = 1;    // Range start hour
input int RangeStartMin   = 0;    // Range start minute
input int RangeEndHour    = 6;    // Range end hour
input int RangeEndMin     = 0;    // Range end minute
input int TradingEndHour  = 22;   // Trading end hour
input int TradingEndMin   = 0;    // Trading end minute

input group "=== Breakout ==="
input ENUM_TIMEFRAMES BreakoutTF = PERIOD_M15;   // Timeframe ยืนยันการเบรก
input bool SkipFirstBarAfterRange = true;        // ข้ามแท่งที่เปิดตรงเวลาจบกรอบ

input group "=== SL / TP ==="
input ENUM_TP_MODE TPMode      = TP_RANGE_SIZE;  // วิธีคำนวณ TP (SL = อีกฝั่งของกรอบ)
input double       RewardRatio = 1.0;            // ใช้เมื่อ TPMode = TP_RR

input group "=== Lot Size ==="
input bool   UseDynamicLot = true;    // คำนวณ lot จาก % ของ balance
input double RiskPercent   = 1.0;     // ความเสี่ยงต่อเทรด (%)
input double FixedLot      = 0.01;    // ใช้เมื่อปิด dynamic lot

input group "=== Protection ==="
input double MaxDrawdownPercent = 20.0;   // หยุดเทรดเมื่อ equity ลงจากจุดสูงสุด (%), 0 = ปิด
input bool   ResetDrawdownGuard = false;  // ล้างสถานะหยุด (ใช้แล้วตั้งกลับ false)
input int    MaxSpreadPoints    = 0;      // Spread สูงสุด (points), 0 = ปิด
input int    MinRangePoints     = 0;      // กรอบแคบสุด (points), 0 = ปิด
input int    MaxRangePoints     = 0;      // กรอบกว้างสุด (points), 0 = ปิด

input group "=== Order ==="
input long MagicNumber     = 20261223;
input int  DeviationPoints = 20;

input group "=== Dashboard ==="
input bool  ShowDashboard  = true;
input int   DashX          = 12;
input int   DashY          = 20;
input int   DashFontSize   = 9;
input color DashTextColor  = clrWhite;
input color DashTitleColor = clrGold;
input color DashBgColor    = C'15,15,20';

#include "Logger.mqh"
#include "Utils.mqh"
#include "Strategy.mqh"
#include "RiskManager.mqh"
#include "Dashboard.mqh"

CTrade   trade;
datetime g_tradedSession    = 0;  // รอบที่ส่งออเดอร์สำเร็จแล้ว
datetime g_lastCloseAttempt = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;

   LogInit();
   trade.SetExpertMagicNumber((ulong)MagicNumber);
   trade.SetDeviationInPoints((ulong)DeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);

   RiskInit();
   StrategyInit();
   SetChartColors();

   if(ShowDashboard)
      DashCreate();
   EventSetTimer(1);

   Log("EA started v" + EA_VERSION);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   DashDestroy();
   if(reason == REASON_REMOVE)
      ObjectsDeleteAll(0, BOX_PREFIX);
   Log("EA stopped, reason=" + IntegerToString(reason));
}

void OnTimer()
{
   datetime now = TimeTradeServer();
   RiskUpdateDrawdown();
   // ไม่มีราคาใหม่ของ symbol นี้ = ตลาดน่าจะปิด ไม่ต้องยิงคำสั่งปิดซ้ำ
   if(now - (datetime)SymbolInfoInteger(_Symbol, SYMBOL_TIME) < 60)
      ManagePositions(now);
   DashUpdate(TimeCurrent());
}

void OnTick()
{
   datetime now = TimeCurrent();
   Session  s   = SessionFor(now);

   UpdateRange(s, now);
   RiskUpdateDrawdown();
   ManagePositions(now);
   CheckEntry(s, now);
   DashUpdate(now);
}

//+------------------------------------------------------------------+
//| ปิดเฉพาะออเดอร์ของ EA นี้ (symbol + magic) เมื่อหมดเวลาหรือชน DD        |
//+------------------------------------------------------------------+
void ManagePositions(const datetime now)
{
   if(g_lastCloseAttempt != 0 && now - g_lastCloseAttempt < 10)
      return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !IsOwnPosition())
         continue;

      // อิงรอบของเวลาที่เปิด ออเดอร์ค้างข้ามวันจึงถูกปิดที่ tick แรก
      datetime opened   = (datetime)PositionGetInteger(POSITION_TIME);
      Session  os       = SessionFor(opened);
      datetime deadline = (opened < os.tradeEnd) ? os.tradeEnd : opened;

      if(!g_halted && now < deadline)
         continue;

      g_lastCloseAttempt = now;
      ResetLastError();
      if(!trade.PositionClose(ticket) || !TradeSucceeded())
         LogTradeError("Close #" + IntegerToString((long)ticket));
   }
}

bool TradeSucceeded()
{
   uint code = trade.ResultRetcode();
   return (code == TRADE_RETCODE_DONE || code == TRADE_RETCODE_PLACED || code == TRADE_RETCODE_DONE_PARTIAL);
}

void LogTradeError(const string where)
{
   Log(StringFormat("ERROR %s | retcode=%u %s | GetLastError=%d",
                    where, trade.ResultRetcode(), trade.ResultRetcodeDescription(), GetLastError()));
}

//+------------------------------------------------------------------+
//| เงื่อนไขเข้า - ประเมินครั้งเดียวต่อแท่ง BreakoutTF                         |
//+------------------------------------------------------------------+
void CheckEntry(const Session &s, const datetime now)
{
   if(!IsNewSignalBar())                       return;
   if(now < s.rangeEnd || now >= s.tradeEnd)   return;
   if(!g_range.final || g_halted)              return;

   int dir = GetSignal(s);
   if(dir == 0)                                return;

   if(g_tradedSession == s.start || HasOwnPosition() || TradedSince(s.start))
      return;
   if(!SpreadAllowed() || !RangeSizeAllowed()) return;
   if(NettingConflict())
   {
      Log("Skip: netting account has a position on this symbol from another source");
      return;
   }

   ENUM_ORDER_TYPE type  = (dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double          entry = SymbolInfoDouble(_Symbol, (dir > 0) ? SYMBOL_ASK : SYMBOL_BID);
   double          sl, tp;

   BuildLevels(dir, entry, sl, tp);
   if(!LevelsValid(dir, sl, tp))
   {
      Log(StringFormat("Skip: invalid SL/TP entry=%.*f sl=%.*f tp=%.*f", _Digits, entry, _Digits, sl, _Digits, tp));
      return;
   }

   double lots = CalcLotSize(type, entry, sl);
   if(lots <= 0)                               return;
   if(!HasEnoughMargin(type, lots, entry))     return;

   ResetLastError();
   bool sent = (dir > 0) ? trade.Buy(lots, _Symbol, 0, sl, tp)
                         : trade.Sell(lots, _Symbol, 0, sl, tp);
   if(sent && TradeSucceeded())
   {
      g_tradedSession = s.start;
      Log(StringFormat("Order sent %s lot=%.2f sl=%.*f tp=%.*f",
                       (dir > 0 ? "BUY" : "SELL"), lots, _Digits, sl, _Digits, tp));
   }
   else
      LogTradeError(dir > 0 ? "Buy" : "Sell");   // ลองใหม่ได้เมื่อมีแท่งใหม่
}

//+------------------------------------------------------------------+
//| Log ทุก deal ของ EA (รวมการปิดด้วย SL/TP)                             |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || !HistoryDealSelect(trans.deal))
      return;
   if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol ||
      HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != MagicNumber)
      return;

   Log(StringFormat("Deal #%I64u %s %s lot=%.2f price=%.*f profit=%.2f",
                    trans.deal,
                    EnumToString((ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY)),
                    EnumToString((ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal, DEAL_REASON)),
                    HistoryDealGetDouble(trans.deal, DEAL_VOLUME),
                    _Digits, HistoryDealGetDouble(trans.deal, DEAL_PRICE),
                    HistoryDealGetDouble(trans.deal, DEAL_PROFIT)));
}
//+------------------------------------------------------------------+
