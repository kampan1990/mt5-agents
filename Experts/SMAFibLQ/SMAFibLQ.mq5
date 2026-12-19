//+------------------------------------------------------------------+
//| SMAFibLQ.mq5                                                      |
//| SMA 1440-720-55-20 + Fib 1.618 + LQ + D&S  (EA version)           |
//| Version: 1.1.0                                                    |
//|                                                                   |
//| 1 สัญญาณ = กลุ่มออเดอร์ N ไม้ (ทิศเดียวกัน):                         |
//|   - ไม้ที่ 1 = market (เป็น "runner" TP ไกล)                        |
//|   - ไม้ที่ 2..N = pending limit ขั้นบันได, TP = SMA20               |
//|   - เมื่อไม้ใดไม้หนึ่งชน TP -> runner เลื่อน SL กันหน้าทุน (+trail)    |
//|     และยกเลิก pending ที่ค้างของกลุ่มนั้น                            |
//|   - Buy / Sell แยกกลุ่มกัน, SL/TP บังคับทุก order                   |
//+------------------------------------------------------------------+
#property copyright "mt5-agents"
#property version   "1.10"
#property strict

#include <Trade\Trade.mqh>
#include "Logger.mqh"
#include "Utils.mqh"
#include "RiskManager.mqh"
#include "Strategy.mqh"

input group "=== Risk Management ==="
input double InpRiskPercent   = 1.0;      // Risk % ของ balance ต่อ "กลุ่ม" (แบ่งเท่าๆ กันทุกไม้)
input double InpMaxDrawdown   = 20.0;     // Max drawdown % จาก peak equity (0 = ปิด)
input double InpMinRR         = 0.0;      // RR ขั้นต่ำของสัญญาณ (0 = ปิด)
input int    InpMaxSpread     = 0;        // spread สูงสุด (points, 0 = ปิด)
input int    InpCooldownBars  = 3;        // รอกี่แท่งหลังเปิดกลุ่ม ก่อนเปิดกลุ่มใหม่
input bool   InpResetHalt     = false;    // true = ล้างสถานะหยุดเพราะ DD แล้วเริ่มใหม่

input group "=== Orders per Signal / Runner ==="
input int    InpOrdersPerSignal = 4;      // จำนวนออเดอร์ต่อสัญญาณ (1 market + N-1 pending)
input double InpPendingSpacingATR = 0.5;  // ระยะห่าง pending แต่ละขั้น = ATR x ค่านี้
input int    InpPendingExpireBars = 20;   // pending หมดอายุหลังกี่แท่ง (0 = ไม่หมดอายุ)
input bool   InpUseRunner     = true;     // เก็บ runner 1 ไม้ต่อรอบ TP
input double InpRunnerRR      = 5.0;      // TP ไกลของ runner = ระยะ SL x ค่านี้
input int    InpBEBufferPts   = 10;       // กันหน้าทุน: SL = ราคาเข้า +/- กี่ points
input double InpRunnerTrailATR= 0.0;      // trail runner หลังกันทุน = ATR x ค่านี้ (0 = ปิด)
input int    InpMaxRunnersPerSide = 3;    // runner ที่กันทุนแล้วสูงสุดต่อฝั่ง (กันสะสมไม่จำกัด)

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
int          g_atrHandle = INVALID_HANDLE;
datetime     g_lastBar   = 0;
int          g_cooldown  = 0;
bool         g_manage    = false;   // มี deal ใหม่ -> ต้องตรวจกลุ่ม/runner

//--- tag ใน comment: "SFL_<groupId>_<T|R>"  T = ไม้ TP ปกติ, R = runner
string GroupTag(const long gid, const string kind)
{
   return "SFL_" + IntegerToString(gid) + "_" + kind;
}

bool ParseTag(const string c, string &gid, string &kind)
{
   if(StringSubstr(c, 0, 4) != "SFL_") return false;
   int p = StringFind(c, "_", 4);
   if(p < 0) return false;
   gid  = StringSubstr(c, 4, p - 4);
   kind = StringSubstr(c, p + 1);
   return true;
}

// SL ถูกเลื่อนมากันหน้าทุนแล้วหรือยัง (Buy: sl >= open, Sell: sl <= open)
bool IsProtected(const long type, const double open, const double sl)
{
   if(sl <= 0) return false;
   double half = SymbolInfoDouble(_Symbol, SYMBOL_POINT) * 0.5;
   return (type == POSITION_TYPE_BUY) ? (sl >= open - half) : (sl <= open + half);
}

//+------------------------------------------------------------------+
int OnInit()
{
   LogInit(InpLogToFile);
   if(InpOrdersPerSignal > 1 &&
      AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Log("ต้องใช้บัญชี Hedging เมื่อ InpOrdersPerSignal > 1 (netting รวมไม้เป็น position เดียว)");
      return INIT_FAILED;
   }
   if(InpRiskPercent <= 0 || InpRiskPercent > 10)
   {
      Log("InpRiskPercent ต้องอยู่ระหว่าง 0-10");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpOrdersPerSignal < 1 || InpOrdersPerSignal > 20)
   {
      Log("InpOrdersPerSignal ต้องอยู่ระหว่าง 1-20");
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
   g_atrHandle = iATR(_Symbol, _Period, InpATRPeriod);
   if(g_atrHandle == INVALID_HANDLE)
   {
      LogError("OnInit/iATR");
      return INIT_FAILED;
   }
   risk.Init(_Symbol, InpMagic, InpRiskPercent, InpMaxDrawdown);
   if(InpResetHalt) { risk.ResetHalt(); Log("ล้างสถานะหยุดเทรดแล้ว (อย่าลืมตั้ง InpResetHalt=false)"); }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);

   Log(StringFormat("เริ่มทำงาน %s %s | risk=%.2f%%/กลุ่ม orders=%d runner=%s maxDD=%.1f%% halted=%s",
                    _Symbol, EnumToString(_Period), InpRiskPercent, InpOrdersPerSignal,
                    InpUseRunner ? "on" : "off", InpMaxDrawdown, risk.IsHalted() ? "YES" : "no"));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   strat.Deinit();
   if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
   Log("หยุดทำงาน reason=" + IntegerToString(reason));
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &req, const MqlTradeResult &res)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) g_manage = true;
}

//+------------------------------------------------------------------+
double CurrentATR()
{
   double b[];
   ArraySetAsSeries(b, true);
   if(CopyBuffer(g_atrHandle, 0, 1, 1, b) != 1) return 0;
   return b[0];
}

// ลบ pending ของ EA; gid = "" ลบทั้งหมด
void DeletePendings(const string gid, const string why)
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(gid != "")
      {
         string g, k;
         if(!ParseTag(OrderGetString(ORDER_COMMENT), g, k) || g != gid) continue;
      }
      ResetLastError();
      if(trade.OrderDelete(t)) Log(StringFormat("ยกเลิก pending #%I64u (%s)", t, why));
      else Log(StringFormat("ยกเลิก pending #%I64u ล้มเหลว retcode=%u | GetLastError=%d", t, trade.ResultRetcode(), GetLastError()));
   }
}

void CloseAll(const string why)
{
   DeletePendings("", why);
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

// นับกลุ่มที่ยัง "ทำงานอยู่" และ runner ที่กันทุนแล้ว ของฝั่ง dir
void CountSide(const int dir, int &active, int &protectedCnt)
{
   active = 0; protectedCnt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if((type == POSITION_TYPE_BUY ? 1 : -1) != dir) continue;
      if(IsProtected(type, PositionGetDouble(POSITION_PRICE_OPEN), PositionGetDouble(POSITION_SL))) protectedCnt++;
      else active++;
   }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      long type = OrderGetInteger(ORDER_TYPE);
      int d = (type == ORDER_TYPE_BUY_LIMIT) ? 1 : (type == ORDER_TYPE_SELL_LIMIT ? -1 : 0);
      if(d == dir) active++;
   }
}

// มีไม้ "T" ของกลุ่ม gid ปิดด้วย TP แล้วหรือยัง (อ่านจาก history, comment ของ deal เข้า)
bool GroupTPHit(const string gid, const datetime since)
{
   if(!HistorySelect(since - 60, TimeCurrent() + 60)) return false;
   ulong pids[];
   int n = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic) continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      if(HistoryDealGetInteger(d, DEAL_REASON) != DEAL_REASON_TP) continue;
      ArrayResize(pids, n + 1);
      pids[n++] = (ulong)HistoryDealGetInteger(d, DEAL_POSITION_ID);
   }
   string want = GroupTag((long)StringToInteger(gid), "T");
   for(int k = 0; k < n; k++)
   {
      if(!HistorySelectByPosition(pids[k])) continue;
      for(int j = HistoryDealsTotal() - 1; j >= 0; j--)
      {
         ulong d = HistoryDealGetTicket(j);
         if(d == 0) continue;
         if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
         if(HistoryDealGetString(d, DEAL_COMMENT) == want) return true;
      }
   }
   return false;
}

// จัดการ runner: ชน TP รอบแรก -> กันหน้าทุน + ยกเลิก pending ; หลังกันทุน -> trail (ถ้าเปิด)
void ManageGroups()
{
   double minD = MinStopDistance(_Symbol) + SymbolInfoDouble(_Symbol, SYMBOL_POINT) * 2;
   double pt   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    dg   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double atr  = CurrentATR();
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // เก็บ ticket ของ runner ก่อน เพราะการอ่าน history/modify ทำให้ selection เปลี่ยน
   ulong tickets[];
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      string g, k;
      if(!ParseTag(PositionGetString(POSITION_COMMENT), g, k) || k != "R") continue;
      ArrayResize(tickets, n + 1);
      tickets[n++] = t;
   }

   for(int r = 0; r < n; r++)
   {
      if(!PositionSelectByTicket(tickets[r])) continue;
      string gid, kind;
      ParseTag(PositionGetString(POSITION_COMMENT), gid, kind);
      long   type = PositionGetInteger(POSITION_TYPE);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      datetime pt0 = (datetime)PositionGetInteger(POSITION_TIME);
      bool buy = (type == POSITION_TYPE_BUY);
      double newSL = 0;

      if(!IsProtected(type, open, sl))
      {
         if(!GroupTPHit(gid, pt0)) continue;
         DeletePendings(gid, "กลุ่มชน TP แล้ว");
         newSL = buy ? open + InpBEBufferPts * pt : open - InpBEBufferPts * pt;
         Log(StringFormat("กลุ่ม %s ชน TP -> กันหน้าทุน runner #%I64u", gid, tickets[r]));
      }
      else if(InpRunnerTrailATR > 0 && atr > 0)
      {
         double cand = buy ? bid - atr * InpRunnerTrailATR : ask + atr * InpRunnerTrailATR;
         if((buy && cand > sl) || (!buy && cand < sl)) newSL = cand;
      }
      if(newSL <= 0) continue;

      // ต้องห่างจากราคาตลาดตาม stops level; ถ้ายังไม่ได้จะลองใหม่รอบถัดไป
      if(buy  && newSL > bid - minD) continue;
      if(!buy && newSL < ask + minD) continue;
      newSL = NormalizeDouble(newSL, dg);

      ResetLastError();
      if(trade.PositionModify(tickets[r], newSL, tp))
         Log(StringFormat("runner #%I64u SL -> %.5f", tickets[r], newSL));
      else
         Log(StringFormat("แก้ SL runner #%I64u ล้มเหลว retcode=%u %s | GetLastError=%d",
                          tickets[r], trade.ResultRetcode(), trade.ResultRetcodeDescription(), GetLastError()));
   }

   // pending ที่กลุ่มไม่มีไม้เปิดเหลือแล้ว (ถูก SL ไปหมด) -> ยกเลิก
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      string g, k;
      if(!ParseTag(OrderGetString(ORDER_COMMENT), g, k)) continue;
      bool alive = false;
      for(int j = PositionsTotal() - 1; j >= 0 && !alive; j--)
      {
         if(PositionGetTicket(j) == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
         string g2, k2;
         if(ParseTag(PositionGetString(POSITION_COMMENT), g2, k2) && g2 == g) alive = true;
      }
      if(!alive) DeletePendings(g, "ไม่มีไม้เปิดของกลุ่มแล้ว");
   }
}

//+------------------------------------------------------------------+
// เปิดกลุ่ม: ไม้ที่ 1 market (runner) + N-1 pending limit
bool OpenGroup(const SSignal &sig)
{
   if(sig.sl <= 0 || sig.tp <= 0) { Log("OpenGroup: SL/TP ไม่ถูกต้อง"); return false; }

   const int    N    = InpOrdersPerSignal;
   const bool   buy  = (sig.dir > 0);
   const int    dg   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   const double minD = MinStopDistance(_Symbol) + SymbolInfoDouble(_Symbol, SYMBOL_POINT) * 2;
   ENUM_ORDER_TYPE type = buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double price = buy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);

   bool   runner = (InpUseRunner && N > 1);
   long   gid    = (long)iTime(_Symbol, _Period, 0);
   double slDist = MathAbs(price - sig.sl);

   // --- ไม้ที่ 1 (market)
   double lot = risk.CalcLot(type, price, sig.sl, N);
   if(lot <= 0) return false;
   if(!risk.MarginOK(type, lot, price)) { Log("Margin ไม่พอ ข้ามสัญญาณ"); return false; }

   double tp1 = sig.tp;
   if(runner) tp1 = NormalizeDouble(buy ? price + slDist * InpRunnerRR : price - slDist * InpRunnerRR, dg);
   string tag1 = GroupTag(gid, runner ? "R" : "T");

   ResetLastError();
   bool ok = buy ? trade.Buy(lot, _Symbol, 0, sig.sl, tp1, tag1)
                 : trade.Sell(lot, _Symbol, 0, sig.sl, tp1, tag1);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
   {
      Log(StringFormat("ส่งออเดอร์ล้มเหลว retcode=%u %s | GetLastError=%d", rc, trade.ResultRetcodeDescription(), GetLastError()));
      return false;
   }
   Log(StringFormat("OPEN %s %s lot=%.2f price=%.5f SL=%.5f TP=%.5f | %s",
                    buy ? "BUY" : "SELL", runner ? "[runner]" : "", lot, trade.ResultPrice(), sig.sl, tp1, sig.reason));

   // --- ไม้ที่ 2..N (pending limit ขั้นบันได, TP = SMA20 ตามสัญญาณ)
   double spacing = CurrentATR() * InpPendingSpacingATR;
   if(N > 1 && spacing <= 0) { Log("ATR = 0 ข้าม pending"); return true; }

   ENUM_ORDER_TYPE_TIME tmode = (InpPendingExpireBars > 0) ? ORDER_TIME_SPECIFIED : ORDER_TIME_GTC;
   datetime exp = (InpPendingExpireBars > 0) ? TimeCurrent() + (datetime)(InpPendingExpireBars * PeriodSeconds()) : 0;
   string tagT = GroupTag(gid, "T");

   for(int k = 1; k < N; k++)
   {
      double lvl = NormalizeDouble(buy ? price - k * spacing : price + k * spacing, dg);
      // ต้องห่างจากราคาตลาด และห่างจาก SL พอ (pending อยู่ระหว่างราคากับ SL)
      double cur = buy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(buy  && (lvl > cur - minD || lvl - sig.sl < minD)) { Log(StringFormat("ข้าม pending #%d @%.5f (ใกล้ราคา/SL เกินไป)", k + 1, lvl)); continue; }
      if(!buy && (lvl < cur + minD || sig.sl - lvl < minD)) { Log(StringFormat("ข้าม pending #%d @%.5f (ใกล้ราคา/SL เกินไป)", k + 1, lvl)); continue; }

      double lotK = risk.CalcLot(type, lvl, sig.sl, N);
      if(lotK <= 0) continue;

      ResetLastError();
      bool okk = buy ? trade.BuyLimit(lotK, lvl, _Symbol, sig.sl, sig.tp, tmode, exp, tagT)
                     : trade.SellLimit(lotK, lvl, _Symbol, sig.sl, sig.tp, tmode, exp, tagT);
      uint rck = trade.ResultRetcode();
      if(!okk || (rck != TRADE_RETCODE_DONE && rck != TRADE_RETCODE_PLACED))
         Log(StringFormat("วาง pending #%d ล้มเหลว retcode=%u %s | GetLastError=%d", k + 1, rck, trade.ResultRetcodeDescription(), GetLastError()));
      else
         Log(StringFormat("PENDING %s LIMIT #%d lot=%.2f @%.5f SL=%.5f TP=%.5f", buy ? "BUY" : "SELL", k + 1, lotK, lvl, sig.sl, sig.tp));
   }
   return true;
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 1) Max drawdown: เช็กทุก tick
   double dd = 0;
   if(risk.CheckDrawdown(dd))
   {
      Log(StringFormat("MAX DRAWDOWN %.2f%% >= %.2f%% -> ปิดทุกไม้ ยกเลิก pending และหยุดเทรด", dd, InpMaxDrawdown));
      CloseAll("max drawdown");
   }
   if(risk.IsHalted()) return;

   // 2) จัดการ runner เมื่อมี deal ใหม่
   if(g_manage) { g_manage = false; ManageGroups(); }

   // 3) ทำงานครั้งเดียวต่อแท่งใหม่ (ใช้แท่งที่ปิดแล้ว = ไม่ repaint)
   datetime bar = iTime(_Symbol, _Period, 0);
   if(bar == 0 || bar == g_lastBar) return;
   g_lastBar = bar;
   ManageGroups();                       // trail + ล้าง pending ค้าง
   if(g_cooldown > 0) g_cooldown--;
   if(g_cooldown > 0) return;
   if(InpMaxSpread > 0 && SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpread) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;

   SSignal sig = strat.Evaluate(ask, bid);
   if(sig.dir == 0) return;

   // Buy/Sell แยกกัน: ฝั่งเดียวกันต้องไม่มีกลุ่มที่ยังไม่กันทุน และ runner กันทุนไม่เกินเพดาน
   int active, prot;
   CountSide(sig.dir, active, prot);
   if(active > 0 || prot >= InpMaxRunnersPerSide) return;

   if(OpenGroup(sig)) g_cooldown = InpCooldownBars;
}
//+------------------------------------------------------------------+
