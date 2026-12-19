# EA Architecture: QuantCore (ชื่อชั่วคราว)

สถานะ: ร่างออกแบบ (ยังไม่มีโค้ด) · ผู้เขียน: mt5-architect · อ้างอิง: `docs/QUANT_BOOK_SPEC.md`, `CLAUDE.md`

## 0. ความสัมพันธ์กับของเดิม

`Experts/GridAI/` มีอยู่แล้ว (AI signal + ATR grid + VWAP basket TP) แต่ **ขัดกฎบังคับใน CLAUDE.md** หลายข้อ:

| กฎ | สถานะ GridAI |
|---|---|
| SL ทุก order | ไม่มี SL ต่อไม้ (`InpEmergencySLPoints = 0`) |
| Max drawdown | มีแค่ลิมิตขาดทุนรายวันแบบ software ไม่มี DD จาก equity peak |
| Lot จาก % balance | lot ตามลำดับคงที่ x multiplier ไม่ผูกกับ balance |
| Event log แก้ไขไม่ได้ / pre-trade fail closed | ไม่มี |

ข้อสรุป: **สร้างโปรเจกต์ใหม่ `Experts/QuantCore/` แยกจาก GridAI** ไม่แก้ GridAI ที่นี่ แนวคิดที่นำมาใช้ซ้ำได้ (ไม่ copy ตรงๆ): `NormalizeVolume` (Utils), การคำนวณ P/L รายวันจาก history (RiskManager.DailyPnL), รูปแบบ `Process()` ที่เรียกทั้ง OnTick/OnTimer
ส่วน grid เป็นเพียงหนึ่งใน "ทางเลือกกลยุทธ์" (หัวข้อ 3.4) และต้องแก้ให้มี SL/hard stop ก่อนจึงจะเสียบเข้า framework นี้ได้

## 1. Overview

- Symbol: XAUUSD (แนะนำเริ่ม) · รองรับ EURUSD/GBPUSD/USDJPY/US30/NAS100/SP500/BTCUSD/ETHUSD ผ่าน symbol profile ใน input
- Timeframe: H1 (baseline) · Strategy ถูกเสียบเปลี่ยนได้
- บัญชี: รองรับทั้ง netting/hedging (EA ถือ 1 position ต่อ magic ต่อ symbol ใน baseline)
- หลักการ: baseline ง่าย, parameter น้อย, validate ก่อน live, fail closed

## 2. โครงสร้างไฟล์

```
Experts/QuantCore/
├── QuantCore.mq5        ← EA หลัก: OnInit/OnTick/OnDeinit, orchestration เท่านั้น ไม่มี logic กลยุทธ์
├── Types.mqh            ← enum/struct กลาง (SignalDecision, OrderState, RiskVerdict, HealthStatus ฯลฯ)
├── Utils.mqh            ← helper + DataHealth + order state machine helper
├── Logger.mqh           ← append-only event log (CSV/JSONL) + sequence + param version hash
├── RiskManager.mqh      ← pre-trade risk, sizing, drawdown/TUW/ES, kill switch
├── OrderManager.mqh     ← ส่ง/ติดตามออเดอร์: state machine, GetLastError, retry, reconciliation
├── Strategy.mqh         ← interface IStrategy + factory
└── strategies/
    ├── StrategyDonchianTrend.mqh   ← baseline
    ├── StrategyTrendEMA.mqh        ← (ทางเลือก, ยังไม่สร้าง)
    ├── StrategyMeanRev.mqh         ← (ทางเลือก, ยังไม่สร้าง)
    └── StrategyGrid.mqh            ← (ทางเลือก, ต้องผ่านข้อบังคับ hard stop)
```

`OrderManager.mqh` และ `Types.mqh` เป็นไฟล์เพิ่มจากโครงมาตรฐานใน CLAUDE.md เพราะ order state machine และ reconciliation ไม่ควรยัดใน Utils/EA หลัก ถ้าต้องการยึดโครง 5 ไฟล์เคร่งครัด ให้รวม OrderManager เข้า Utils ได้แต่ Utils จะบวม (ดูคำถามข้อ 9)

### ลำดับสร้างไฟล์และ dependency (สำหรับ mt5-coder)

```
Types.mqh → Utils.mqh → Logger.mqh → RiskManager.mqh → OrderManager.mqh → Strategy.mqh → strategies/* → QuantCore.mq5
```

| ไฟล์ | พึ่งพา |
|---|---|
| Utils | Types |
| Logger | Types, Utils |
| RiskManager | Types, Utils, Logger |
| OrderManager | Types, Utils, Logger, RiskManager (เรียก PreTradeCheck ก่อนส่งทุกครั้ง) |
| Strategy / strategies | Types, Utils (ห้ามพึ่ง RiskManager/OrderManager: strategy แค่เสนอ intent) |
| QuantCore.mq5 | ทุกไฟล์ |

กฎ: Strategy **ห้ามส่ง order เอง** ได้แค่คืน `SSignal`; ทุก order ผ่าน OrderManager → RiskManager เท่านั้น

## 3. Interface และ signature (สเปก ไม่ใช่โค้ดเต็ม)

### 3.1 Types.mqh

```
enum ENUM_SIGNAL_DIR   { SIG_NONE=0, SIG_LONG=1, SIG_SHORT=-1 };
enum ENUM_SIGNAL_KIND  { SIGK_ENTRY, SIGK_EXIT, SIGK_HOLD };
enum ENUM_RISK_VERDICT { RISK_ALLOW, RISK_BLOCK_HARD, RISK_BLOCK_SOFT, RISK_BLOCK_STALE };  // STALE = fail closed
enum ENUM_HEALTH       { HEALTH_OK, HEALTH_DEGRADED, HEALTH_BAD };
enum ENUM_ORDER_STATE  { OS_NEW, OS_SENT, OS_ACK, OS_PARTIAL, OS_FILLED, OS_CANCELED, OS_REJECTED, OS_EXPIRED };

struct SSignal {      // output ของ Strategy
   ENUM_SIGNAL_KIND kind;
   ENUM_SIGNAL_DIR  dir;
   double           sl_distance;     // หน่วยราคา (เช่น k*ATR) บังคับ > 0 เมื่อ kind=ENTRY
   double           tp_distance;     // บังคับ > 0 เมื่อ kind=ENTRY
   double           edge_mu;         // ประมาณ expected return ต่อ trade (ถ้ามี) ใช้กับ Kelly cap, 0 = ไม่ทราบ
   double           edge_sigma;      // ความแปรปรวนของ edge (รวม parameter uncertainty), 0 = ไม่ทราบ
   datetime         decision_time;   // เวลาแท่งที่ตัดสินใจ (point-in-time)
   double           decision_price;  // ราคา ณ decision (ใช้คำนวณ implementation shortfall)
   string           reason;          // ข้อความสั้นสำหรับ log
};
struct SOrderIntent  { ENUM_SIGNAL_DIR dir; double lots; double sl; double tp; ulong magic; string comment; SSignal sig; };
struct SRiskSnapshot { double equity, balance, peak_equity, dd_pct, tuw_bars, daily_pnl, es_est, exposure_lots; datetime asof; };
```

### 3.2 Strategy.mqh — interface ที่เสียบเปลี่ยนได้

```
class IStrategy {
public:
   virtual bool   Init(const string sym, const ENUM_TIMEFRAMES tf)        = 0;  // สร้าง indicator handle, validate params
   virtual void   Deinit()                                                = 0;
   virtual int    WarmupBars()                                            = 0;  // ต้องการแท่งย้อนหลังกี่แท่ง ก่อนให้สัญญาณ
   virtual bool   OnNewBar(SSignal &out, const bool has_position,
                           const ENUM_SIGNAL_DIR pos_dir)                  = 0;  // เรียกเฉพาะตอนแท่งใหม่ปิด; true = มีสัญญาณใน out
   virtual string Name()                                                   = 0;
   virtual string ParamHash()                                              = 0;  // hash ของ parameter (ลง log ต่อ trade)
   virtual int    ParamSetCount()                                          = 0;  // จำนวนชุดที่ optimize ไว้ (ใช้ Deflated Sharpe)
};
IStrategy* CreateStrategy(const ENUM_STRATEGY_ID id);   // factory; คืน NULL = ล้มเหลว => EA ไม่เริ่ม
```

ข้อบังคับของ Strategy ทุกตัว:
1. อ่านเฉพาะแท่งที่ปิดแล้ว (index >= 1) ห้ามใช้แท่ง 0 ในการตัดสิน (กัน look-ahead / repaint)
2. ต้องคืน `sl_distance > 0` และ `tp_distance > 0` ทุก ENTRY (ไม่งั้น OrderManager ปฏิเสธ)
3. ใช้ hysteresis: threshold เข้า != threshold ออก
4. ไม่มี state ที่ซ่อนนอก class (เพื่อ reproducible ใน tester)

### 3.3 Baseline: Donchian Trend (H1, XAUUSD)

- Long เข้า: close[1] > highest(high, N_entry) ของแท่ง [2..N_entry+1] และ filter ผ่าน; Short กลับกัน
- Exit (hysteresis): ออกเมื่อ close[1] < lowest(low, N_exit) สำหรับ long (N_exit < N_entry) เพิ่มจาก SL/TP ที่ตั้งตั้งแต่ต้น
- Filter: ATR(14) ต้องอยู่ในช่วง [min,max] (กัน volatility ผิดปกติ) และ spread ผ่าน (อยู่ใน RiskManager/DataHealth)
- SL = SL_ATR_mult x ATR (แนะนำ 2.0), TP = TP_ATR_mult x ATR (แนะนำ 4.0 → R:R 1:2)

เหตุผลที่เลือก:
- parameter น้อย (N_entry, N_exit, SL mult, TP mult, ATR filter) → ชุดที่ optimize น้อย → ลด multiple-testing / winner's curse ตามหนังสือ
- trend-following มี payoff แบบ positive skew ทอง trend ยาวได้ในหลายช่วง แพ้บ่อยแต่แพ้ไม่ลึกเพราะมี SL
- ตัดสินที่แท่งปิดเท่านั้น → ทดสอบใน tester แล้วตรงกับ live มากกว่ากลยุทธ์ที่ขึ้นกับ tick
- ไม่เพิ่ม lot ตอนขาดทุน ไม่มี tail แบบ grid/martingale
- ตรวจสอบง่าย: ถ้า baseline นี้ผ่าน walk-forward ไม่ได้ ความซับซ้อนที่เพิ่มก็ไม่น่าจะช่วย

ข้อจำกัดที่ต้องบอกผู้ใช้: ไม่มีหลักประกันว่ากำไร; trend ทองอาจแผ่วเป็นช่วงยาว (time under water สูง); ผลขึ้นกับ spread/slippage ช่วงข่าว

### 3.4 ทางเลือกอื่น (สั้นๆ)

| กลยุทธ์ | ข้อดี | ข้อเสีย/ความเสี่ยง | เงื่อนไขที่ต้องมี |
|---|---|---|---|
| Trend (EMA cross + ADX) | เข้าใจง่าย ใกล้ baseline | whipsaw ตอนไซด์เวย์, ต้องมี hysteresis | เหมือน baseline |
| Mean reversion (BB/RSI) | winrate สูง | tail loss เมื่อ trend ทะลุ, edge หายเมื่อ regime เปลี่ยน | ประมาณ half-life เป็น interval; stationarity test ของ residual; time-stop = c x half-life; SL บังคับ |
| Grid | กำไรเล็กสม่ำเสมอในไซด์เวย์ | tail ใหญ่เมื่อ trend, margin โต | **SL ต่อ basket/ต่อไม้ + hard stop DD**; ห้าม unlimited levels; ห้าม martingale เกิน 2.0 / 4-5 ครั้ง; ประเมินด้วย ES ไม่ใช่ MaxDD อย่างเดียว; แจ้งเตือนความเสี่ยงสูง |

### 3.5 RiskManager.mqh

```
class CRiskManager {
public:
   bool   Init(const SRiskConfig &cfg);                       // false = EA ไม่เริ่ม
   void   OnTickUpdate();                                     // อัปเดต equity peak, DD, TUW, daily pnl (cache ตาม bar/วินาที)
   ENUM_RISK_VERDICT PreTradeCheck(const SOrderIntent &in, string &reason);   // คำนวณ risk "หลัง" เปิดออเดอร์นี้จริง
   double CalcLots(const double sl_distance, const SSignal &sig);             // lot = min(risk% lot, kelly_cap, margin_cap, max_lot)
   double KellyCapLots(const SSignal &sig, const double sl_distance);         // fractional Kelly เป็นเพดานบน; คืน big ถ้า edge ไม่ทราบ -> ไม่ใช้เป็นตัวตัดสิน
   bool   KillSwitchActive();                                 // Emergency Stop: input flag + global variable + DD breach
   void   TriggerKill(const string why);                      // latch ไว้จนกว่าผู้ใช้ reset มือ
   SRiskSnapshot Snapshot();
};
```

หลักการ:
- **Fail closed:** snapshot เก่าเกิน `InpMaxRiskAgeSec`, ค่าไม่ครบ (equity<=0, tick ว่าง, ATR=0), DataHealth != OK → `RISK_BLOCK_STALE` ไม่เทรด
- **Hard limit = บล็อกเลย; soft limit = บล็อกจน `InpSoftOverride` ถูกตั้ง** และ override ถูก append ลง log ไม่ทับผลเดิม
- **Lot sizing:** `lot_risk = (balance x RiskPercent%) / (sl_distance / tick_size x tick_value)` แล้วปัด step/min/max
- **Fractional Kelly เป็นเพดานบนเท่านั้น:** `f ≈ mu/(sigma^2 + mu^2)` x `KellyFraction` (0.25); ใช้ได้เมื่อ mu, sigma มาจากผล walk-forward ที่มีความไม่แน่นอน; เช็ค `1 + f x R > 0`; ถ้า f <= 0 → บล็อก (edge ไม่เป็นบวก); lot สุดท้าย = min(lot_risk, lot_kelly, ...) ห้ามเกิน lot_risk
- **Drawdown:** `D = 1 - equity/peak_equity` (peak ตาม equity ไม่ใช่ balance); breach → ปิด position + latch kill; รายงาน **time under water** (จำนวนบาร์ตั้งแต่ peak ล่าสุด) และมี soft limit ที่ TUW
- **ES:** ประมาณจาก trade P&L ย้อนหลังของ EA เอง (หน้าต่างเลื่อน, ต้องมีอย่างน้อย `InpESMinTrades` ไม่งั้นข้ามและใช้ limit อื่น) คู่กับ VaR; เกิน limit → ลด risk% ลงครึ่ง (soft) หรือบล็อก (hard)
- **Exposure cap รวม:** รวม lot/notional ทุก position ของ magic นี้ (และถ้าเปิดหลาย symbol ให้รวมข้าม symbol; correlation กระโดดช่วงวิกฤตจึงใช้ cap ตายตัว ไม่ใช้ correlation)
- **Consecutive loss:** หยุดพักเมื่อแพ้ติด N ครั้ง; **Daily loss limit:** หยุดทั้งวัน
- **Drift/health response:** ถ้า DataHealth degraded ต่อเนื่อง หรือ metric live เบี่ยงจาก backtest เกินเกณฑ์ → ลด risk% / หยุด (ดูหัวข้อ 7)

### 3.6 OrderManager.mqh

```
class COrderManager {
public:
   bool   Init(const long magic, const int deviation);
   bool   Submit(const SOrderIntent &in);          // 1) Risk.PreTradeCheck 2) ตรวจ SL/TP>0 3) OrderSend 4) GetLastError/retcode 5) log ทุก state
   void   OnTradeTransaction(const MqlTradeTransaction &t, const MqlTradeRequest &r, const MqlTradeResult &res);   // ขับ state machine
   bool   ClosePosition(const ulong ticket, const string why);
   void   CloseAll(const string why);              // ใช้โดย kill switch
   bool   Reconcile();                             // เทียบ position/volume/SL/TP ที่ EA เชื่อ vs ที่โบรกเกอร์มีจริง; ไม่ตรง = log + kill/แก้
   bool   HasPosition(ENUM_SIGNAL_DIR &dir);
};
```

State machine: `NEW → SENT → ACK → (PARTIAL →) FILLED` หรือ `REJECTED / CANCELED / EXPIRED`
Invariant: (1) terminal state แล้วห้ามเปลี่ยน (2) filled_volume <= requested_volume และ conserved (3) ทุก transition = 1 event ใน log (4) position ที่ไม่มี SL/TP หลัง fill → ตั้งทันที หรือปิดทันที และ log เป็น critical
Retry: เฉพาะ retcode ที่ retry ได้ (requote, price changed, timeout) สูงสุด `InpMaxRetries`; retcode อื่น = REJECTED, ไม่ retry
ต้นทุน: log decision_price, send_time, fill_price, fill_time → implementation shortfall และ latency

### 3.7 Logger.mqh

```
bool   LogInit(const string runId, const string paramHash, const string ruleVersion);   // เปิดไฟล์โหมด append
void   LogEvent(const ENUM_EVENT_TYPE type, const string payload_kv);   // เติม seq, server_time, local_time, paramHash, ruleVersion อัตโนมัติ
void   LogError(const string where, const int code);                    // รวม GetLastError() + retcode
```

- Append-only: เปิดไฟล์แบบต่อท้าย ไม่เคยเขียนทับ/ลบ/แก้บรรทัดเดิม; แก้ผิดต้อง append event ใหม่ (CORRECTION)
- ทุกบรรทัด: `seq, server_time, event_type, symbol, magic, param_hash, rule_version, key=value...`; seq เพิ่มทีละ 1 ต่อ run (ช่อง gap = ตรวจพบการสูญหาย)
- Event types ขั้นต่ำ: INIT, PARAMS, DATA_HEALTH, SIGNAL, RISK_CHECK, ORDER_STATE, FILL (cost), POSITION_CLOSE, RECONCILE, KILL, OVERRIDE, DEINIT
- ผล backtest/optimization ต้องมี event `OPT_RUN` เพื่อนับจำนวนชุด parameter ที่ทดสอบ (ใช้ Deflated Sharpe)
- ข้อจำกัด: ไฟล์ใน MT5 sandbox แก้ไขได้โดยผู้ใช้เอง "ไม่ย้อนแก้ได้" ในเชิงโปรแกรม ถ้าต้องการ tamper-evident จริงให้เพิ่ม hash chain (hash ของบรรทัดก่อนหน้าในบรรทัดถัดไป) → ตั้งเป็น option

### 3.8 Utils.mqh

```
double NormalizeVolume(sym, vol);  double NormalizePrice(sym, p);  double PointsToPrice(sym, pts);
ENUM_HEALTH CheckDataHealth(const string sym, const ENUM_TIMEFRAMES tf, const SHealthCfg &cfg, string &reason);
bool   IsTradingSession(datetime server_time, const SSessionCfg &cfg);
bool   IsNewsBlackout(datetime server_time);               // option: อ่านจาก input windows หรือไฟล์ CSV; ปิดได้
bool   IsNewBar(const string sym, const ENUM_TIMEFRAMES tf);
string HashParams(...);                                    // สำหรับ ParamHash
```

DataHealth ตรวจ: tick เก่ากว่า `InpMaxTickAgeSec`, spread > `InpMaxSpreadPoints` (หรือ > k x median spread), แท่งขาด/ช่องว่างเวลาผิดปกติ, ราคา <= 0 หรือกระโดดเกิน `InpMaxJumpATR`, `SymbolInfoTick` ล้มเหลว, ตลาดปิด/trade mode ไม่ใช่ FULL
แยก "เวลาของข้อมูล" (bar time) กับ "เวลาที่รู้" (TimeCurrent/TimeLocal) ใน log

## 4. Input parameters (ค่าเริ่มต้นแนะนำ สำหรับ XAUUSD H1)

| Group | Parameter | Default | คำอธิบาย |
|---|---|---|---|
| General | InpMagic | 20261201 | Magic number ต้องไม่ซ้ำกับ GridAI (20260501) |
| General | InpStrategyId | STRAT_DONCHIAN | เลือกกลยุทธ์ผ่าน factory |
| General | InpTimeframe | PERIOD_H1 | |
| General | InpEmergencyStop | false | true = ปิดทุกอย่างและหยุดเทรดทันที (ตรวจทุก tick) |
| General | InpComment | "QC" | |
| Risk | InpRiskPercent | 0.5 | % ของ balance เสี่ยงต่อ trade (เริ่มต่ำ) |
| Risk | InpMaxDrawdownPct | 15.0 | DD จาก equity peak ที่ปิดทั้งหมด + latch kill (hard) |
| Risk | InpSoftDrawdownPct | 8.0 | ลด risk% ลงครึ่ง/บล็อก entry ใหม่ (soft) |
| Risk | InpDailyLossPct | 3.0 | ขาดทุนรายวัน % balance ต้นวัน → หยุดทั้งวัน |
| Risk | InpMaxTrades | 1 | จำนวน position พร้อมกัน (baseline = 1) |
| Risk | InpMaxConsecLosses | 4 | แพ้ติดกัน → พัก `InpCooldownBars` |
| Risk | InpCooldownBars | 24 | บาร์ที่พัก |
| Risk | InpKellyFraction | 0.25 | สัดส่วนของ Kelly (เพดานบนเท่านั้น); 0 = ปิด |
| Risk | InpMaxLot | 1.0 | lot สูงสุดต่อ order |
| Risk | InpMaxExposureLots | 1.0 | lot รวมสูงสุดทั้งบัญชีของ EA |
| Risk | InpMinMarginLevel | 300 | margin level % ขั้นต่ำก่อนเปิด |
| Risk | InpMaxTUWBars | 1500 | time under water สูงสุด (H1 ≈ 2 เดือน) → soft stop |
| Risk | InpESConfidence / InpESLimitPct | 97.5 / 2.5 | ES รายเทรด (% balance) ถ้าเกิน → ลด risk |
| Risk | InpESMinTrades | 50 | จำนวน trade ขั้นต่ำก่อนใช้ ES |
| Risk | InpMaxRiskAgeSec | 5 | อายุ snapshot สูงสุด (เกิน = fail closed) |
| Strategy | InpNEntry / InpNExit | 20 / 10 | Donchian เข้า/ออก (hysteresis, NExit < NEntry) |
| Strategy | InpATRPeriod | 14 | |
| Strategy | InpSLATR / InpTPATR | 2.0 / 4.0 | SL/TP เป็น x ATR (บังคับ > 0) |
| Strategy | InpATRMinPts / InpATRMaxPts | 0 / 0 | filter ช่วง ATR (0 = คำนวณจาก percentile ในช่วง train; กำหนดค่าตายตัวหลัง validate) |
| Strategy | InpAllowShort | true | |
| Session | InpStartHour / InpEndHour | 7 / 20 | เวลา server (London+NY) ปรับตามโบรกเกอร์ GMT offset |
| Session | InpFridayCutHour | 18 | ไม่เปิดใหม่หลังนี้วันศุกร์ |
| Session | InpUseNewsFilter | false | option; ถ้าเปิดใช้ `InpNewsBlackoutMin` = 30 |
| Session | InpCloseBeforeWeekend | true | ปิด position ก่อนตลาดปิดสุดสัปดาห์ (กัน gap) |
| Data | InpMaxSpreadPoints | 40 | XAUUSD 2 หลัก; ตรวจ digits ของโบรกเกอร์ |
| Data | InpMaxTickAgeSec | 10 | |
| Data | InpMaxJumpATR | 3.0 | ราคากระโดดต่อ tick เกินนี้ = ผิดปกติ |
| Exec | InpDeviation | 30 | slippage (points) |
| Exec | InpMaxRetries | 2 | |
| Exec | InpReconcileMin | 5 | ความถี่ reconciliation (นาที) |
| Log | InpLogToFile / InpLogHashChain | true / false | |
| Log | InpRunId | "" | ว่าง = สร้างอัตโนมัติ |

หมายเหตุ: ตัวเลขทั้งหมดเป็นจุดเริ่มต้นที่ conservative ไม่ใช่ค่าที่ optimize แล้ว ห้ามนำไป live โดยไม่ผ่านหัวข้อ 7

## 5. Flow

### OnInit (ล้มเหลวข้อใดข้อหนึ่ง = `INIT_FAILED`, fail closed)
1. ตรวจ symbol/timeframe/สิทธิ์เทรด/trade mode, digits, tick size/value, volume min/step/max
2. Validate input: `RiskPercent` ∈ (0,2], `MaxDD` > `SoftDD`, `NExit < NEntry`, `SLATR>0`, `TPATR>0`, `MaxTrades>=1`, magic ไม่เป็น 0
3. `LogInit` → log INIT + PARAMS (+ paramHash, ruleVersion)
4. สร้าง Strategy จาก factory + `Init`; โหลด `WarmupBars` ถ้าประวัติไม่พอ → ล้มเหลว
5. `Risk.Init`: อ่าน peak_equity ที่เก็บใน Global Variable (กัน peak รีเซ็ตเมื่อรีสตาร์ท), คำนวณ daily pnl จาก history, อ่านสถานะ kill ที่ latch ไว้
6. `Orders.Init` + `Reconcile()` ครั้งแรก (adopt/ตรวจ position เดิมของ magic นี้; ถ้ามี position ไม่มี SL/TP → ตั้งหรือปิด)
7. ตั้ง `EventSetTimer(1)` สำหรับ watchdog (ตรวจ kill switch/health/reconcile เมื่อไม่มี tick)

### OnTick
```
1. if InpEmergencyStop or Risk.KillSwitchActive(): Orders.CloseAll(); log; return
2. Risk.OnTickUpdate()                      // equity, peak, DD, TUW, daily pnl
3. if DD >= MaxDD or DailyLoss breach: Risk.TriggerKill(); Orders.CloseAll(); return
4. health = CheckDataHealth(); log เมื่อสถานะเปลี่ยน; if health == BAD: return   // fail closed (ไม่เปิดใหม่; position เดิมยังมี SL ฝั่งโบรกเกอร์)
5. if not IsNewBar(): return                // logic กลยุทธ์ตัดสินบนแท่งปิดเท่านั้น
6. SSignal s; if not Strategy.OnNewBar(s, has_pos, pos_dir): return
7. if s.kind == EXIT: Orders.ClosePosition(...)
8. if s.kind == ENTRY:
     - ตรวจ session / news / weekend / cooldown / max trades
     - lots = Risk.CalcLots(s.sl_distance, s)
     - intent = สร้าง SOrderIntent (sl/tp ถูกคำนวณจาก distance และ normalize; stops level ตรวจแล้ว)
     - Orders.Submit(intent)                // ภายในเรียก PreTradeCheck + GetLastError + log
```
OnTimer (ทุก 1 วินาที): ตรวจ kill/emergency flag, `Reconcile()` ตามช่วง, flatten ก่อนสุดสัปดาห์, flush log
OnTradeTransaction: ขับ order state machine, อัปเดตสถิติ trade (consecutive loss, ES window) เมื่อปิด position
OnDeinit: log DEINIT + เหตุผล, บันทึก peak_equity/kill state ลง Global Variable, release handles (ไม่ปิด position เอง ยกเว้น kill)

## 6. ตาราง Risk Limits

| Limit | ประเภท | Default | เมื่อชน | หมายเหตุ |
|---|---|---|---|---|
| SL/TP ต่อ order | Hard | บังคับ > 0 | บล็อก order | ตรวจใน PreTradeCheck และหลัง fill |
| Max Drawdown (equity peak) | Hard | 15% | ปิดทั้งหมด + latch kill | reset ด้วยมือเท่านั้น |
| Soft Drawdown | Soft | 8% | ลด risk% ครึ่ง/บล็อก entry ใหม่ | override ต้องลง log |
| Daily loss | Hard | 3% | หยุดทั้งวัน | ใช้ balance ต้นวัน |
| Risk ต่อ trade | Hard | 0.5% | ปัด lot ลง | lot = min ของทุกเพดาน |
| Fractional Kelly cap | Hard (เพดาน) | 0.25 Kelly | ลด lot; f<=0 → บล็อก | ใช้ได้เมื่อมีค่า mu/sigma |
| Max open trades | Hard | 1 | บล็อก | |
| Exposure รวม | Hard | 1.0 lot | บล็อก | รวมข้าม symbol ถ้ามีหลายตัว |
| Max lot ต่อ order | Hard | 1.0 | ปัดลง | |
| Margin level | Hard | 300% | บล็อก | |
| Consecutive losses | Soft | 4 | cooldown 24 bar | |
| Time under water | Soft | 1500 bar | หยุด entry ใหม่ + แจ้ง | ทบทวนกลยุทธ์ |
| ES รายเทรด (97.5%) | Soft→Hard | 2.5% balance | ลด risk / บล็อก | ใช้เมื่อ trade >= 50 |
| Spread | Hard | 40 pts | ไม่เปิดใหม่ | |
| Data health BAD | Hard | — | fail closed | tick เก่า/ข้อมูลขาด/ราคากระโดด |
| Risk snapshot อายุ | Hard | 5 s | fail closed | |
| Session / Friday cut / weekend | Hard | ตาม input | ไม่เปิดใหม่ / flatten | |
| News filter | Option | ปิด | ไม่เปิดใหม่ในช่วง blackout | |
| Emergency Stop | Hard | false | ปิดทุกอย่างทันที | input + Global Variable |
| Reconciliation break | Hard | — | log + แก้หรือ kill | ตรวจระดับ position/volume/SL/TP |

## 7. แผน Validation / Backtest

หลัก: ผลที่ reproduce ไม่ได้ ไม่ใส่เงินจริง; ตัดสินด้วย net P&L หลังต้นทุน ไม่ใช่ accuracy

1. **Data:** tick จริง (every tick based on real ticks) จากโบรกเกอร์เป้าหมาย, ตรวจ gap/ข้อมูลผิด, ระบุ spread/commission/swap จริง; ทดสอบด้วย spread +50% เป็น stress
2. **แบ่งช่วง:** (ก) Train/Optimize (ข) **Embargo/Purge** (ค) Validation (ง) Embargo (จ) Final holdout ที่ **ไม่แตะจนกว่าจะเลือก parameter เสร็จ** ใช้ครั้งเดียว
3. **Walk-forward:** expanding หรือ rolling; test อยู่หลัง train เสมอ; ห้าม random K-fold; ช่องว่าง purge/embargo >= horizon สูงสุดของ trade (เช่น ถือสูงสุด ≈ N bar) เพราะ MT5 Strategy Tester ไม่ทำให้ จึงต้องแบ่งช่วงวันที่เองและ optimize ทีละ fold (แนะนำ script ภายนอก/ตั้ง forward period; ใช้ 2 pass: optimize ใน train → รันค่าที่ได้ใน test)
4. **นับ trials:** log `OPT_RUN` ทุกชุด parameter ที่ลอง; คำนวณ **Deflated Sharpe** / Bonferroni-BH จากจำนวนชุด; baseline จงใจมี parameter น้อย
5. **รายงานต่อ fold และ pooled:** net profit, profit factor, Sharpe พร้อม **CI 95%** (ไม่ใช่ตัวเลขเดี่ยว), MaxDD, **time under water**, ES 97.5%, win rate, avg R, จำนวน trade, turnover; เก็บ fold ที่ fail ไว้ ห้ามตัดทิ้ง
6. **MaxDD ไม่ใช่ตัวเลขเดียว:** block bootstrap ของ trade/รายวัน → ช่วงของ MaxDD และ TUW; ตั้ง `InpMaxDrawdownPct` ให้ > MaxDD ที่ percentile 95 ของ bootstrap อย่างมีเหตุผล (ไม่ใช่ตามผลเดี่ยว)
7. **Robustness:** sensitivity ของ parameter (plateau ไม่ใช่ peak เดี่ยว), stress spread/slippage, ช่วง regime ต่างกัน (เทรนด์/ไซด์เวย์/วิกฤต), ทดสอบ latency delay
8. **เกณฑ์ผ่านตัวอย่าง (ปรับได้):** ทุก/เกือบทุก fold ไม่ขาดทุนหนัก, PF หลังต้นทุน > 1.2 ใน pooled OOS, ขอบล่าง CI ของ Sharpe > 0 หลัง deflate, ไม่มี fold เดียวครอง profit, MaxDD bootstrap p95 < limit
9. **Forward/Demo:** อย่างน้อย 2-3 เดือน (หรือ >= 100 trade) บน demo/เงินน้อย; เปรียบเทียบกับ backtest ราย trade (fill price, slippage, spread)
10. **Live monitoring (ตามลำดับหนังสือ):** ความครบ/ถูกต้องของข้อมูล → distribution ของ feature (ATR, spread) → event rate (จำนวน signal) → loss/ES → net P&L; เบี่ยงต่อเนื่อง → ลด risk% แล้วหยุด
11. **Reproducibility:** input/set file เก็บใน repo + hash, seed คงที่ในส่วน bootstrap, version ของ rule ใน log ทุก trade
12. ข้อจำกัด: ผล tester ≠ live; ข้อมูล tick ของโบรกเกอร์แต่ละที่ต่างกัน

บทบาท agent: mt5-coder เขียน → mt5-reviewer ตรวจกฎบังคับ/edge cases → mt5-backtester ทำข้อ 1-8 → doc-writer → git-manager

## 8. Edge cases ที่ mt5-coder ต้องระวัง

- ตรวจ `SYMBOL_TRADE_STOPS_LEVEL` / `FREEZE_LEVEL` ก่อนตั้ง SL/TP; SL/TP ต้อง normalize ตาม digits/tick size
- Hedging vs netting: query position ตาม magic + symbol เสมอ, ไม่ assume ticket
- Partial fill, requote, off quotes, market closed, trade disabled → map retcode เป็น state ให้ครบ
- `OrderCalcMargin` ก่อนเปิด; lot ปัดตาม step/min/max; ถ้าปัดแล้ว lot < min → ไม่เทรด (ไม่ปัดขึ้นเกิน risk)
- tick_value ของโบรกเกอร์ที่ currency บัญชีต่างจาก profit currency → ใช้ `SYMBOL_TRADE_TICK_VALUE_LOSS`
- รีสตาร์ทกลางคัน: peak_equity/kill state ต้องคงอยู่ (Global Variable), daily pnl คำนวณจาก history
- แท่งแรกหลัง gap/สุดสัปดาห์: ATR และ jump filter ต้องไม่ทำให้ SL ผิด
- ห้ามอ่านแท่ง 0 ใน Strategy; ห้ามใช้ `iHigh` ฯลฯ แบบ non-series ปนกัน (กำหนด `ArraySetAsSeries` ชัด)
- Strategy Tester: WebRequest/ไฟล์ภายนอกอาจใช้ไม่ได้ (news filter ต้องมี fallback = ปิด)
- Log ล้มเหลว (เปิดไฟล์ไม่ได้) = ถือเป็น fail closed ไม่เทรด

## 9. คำถามที่ผู้ใช้ต้องตัดสินใจ

1. **กลยุทธ์:** ใช้ baseline Donchian Trend (H1) ก่อนหรือไม่? หรืออยากเริ่มจากอย่างอื่น (EMA trend / mean reversion / grid)? ถ้า grid ยอมรับ SL + hard stop DD ตามกฎบังคับหรือไม่ (GridAI เดิมไม่มี SL)
2. **ทุน/บัญชี:** ขนาด balance, สกุลเงิน, ประเภทบัญชี (hedging/netting), โบรกเกอร์ (spread, ชื่อ symbol เช่น XAUUSD vs GOLD)
3. **ความเสี่ยงที่ยอมรับได้:** risk ต่อ trade (แนะนำ 0.5%), Max DD (แนะนำ 15%), daily loss (3%) ปรับได้ไหม
4. **Symbol/Timeframe:** เฉพาะ XAUUSD H1 หรือหลาย symbol (ถ้าหลาย symbol ต้องเพิ่ม exposure cap ข้าม symbol)
5. **Trading session:** ใช้ London+NY (เวลา server ตามโบรกเกอร์) ตามที่เสนอหรือไม่ และ GMT offset ของโบรกเกอร์คือเท่าไร
6. **News filter:** เปิดใช้หรือไม่ มีแหล่งข้อมูลปฏิทินหรือจะกรอกช่วงเวลาเอง
7. **ข้อมูลทดสอบ:** มี tick data / ช่วงเวลากี่ปีที่จะใช้; จะใช้ script นอก MT5 สำหรับ walk-forward + purge/embargo + bootstrap หรือไม่ (MT5 ทำเองไม่ได้ครบ)
8. **GridAI เดิม:** ปล่อยไว้ (เป็นโปรเจกต์แยก), ปรับให้ผ่านกฎ, หรือเลิกใช้? โดยเฉพาะ README ระบุว่ามี API key ใน input และเรียก AI ผ่าน WebRequest ซึ่ง backtest ไม่ได้
9. **โครงสร้างไฟล์:** ยอมให้เพิ่ม `Types.mqh`, `OrderManager.mqh`, โฟลเดอร์ `strategies/` เกินโครง 5 ไฟล์ใน CLAUDE.md หรือไม่ (ถ้าไม่ จะรวมเข้า Utils/EA หลัก)
10. **การปฏิบัติเมื่อ kill:** ให้ปิดทุก position ทันที หรือแค่หยุดเปิดใหม่ (ปล่อย SL/TP ทำงาน)
11. **เกณฑ์ผ่านก่อน live:** ยอมรับเกณฑ์ในหัวข้อ 7 ข้อ 8 หรือไม่ และระยะ demo ขั้นต่ำเท่าไร
