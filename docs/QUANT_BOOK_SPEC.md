# Spec จากหนังสือ "Quant Interviews" (J. Polec, v1.0.5) — บท 1, 8, 9, 10, 12

สรุปเฉพาะหลักการที่นำมาใช้กับ MT5 EA ได้ ใช้เป็น input ให้ `mt5-architect`
(เนื้อหามาจาก "30-second answer" ของแต่ละคำถามในหนังสือ ยังไม่ได้อ่านการพิสูจน์เต็ม)

## 1. หลักคิดหลัก

> "ผลลัพธ์ที่ reproduce ไม่ได้ ไม่ควรใส่เงินจริง" และ "ต้องพิสูจน์ว่า *ไม่มี* leakage"

1. เริ่มจาก baseline ง่ายๆ ก่อน แล้วค่อยถามว่าความซับซ้อนเพิ่มข้อมูลจริงหรือไม่
2. ตัวเลข Sharpe ที่ดี ต้องถามก่อนว่าทดสอบมากี่กลยุทธ์ก่อนเลือกตัวนี้
3. ตัดสินด้วย **net expected utility** (หลังต้นทุน, tail loss, capacity) ไม่ใช่ accuracy หรือ t-stat

## 2. Validation ของกลยุทธ์ (บท 1, 8, 12) → ใช้ก่อนขึ้น live

| ประเด็น | กฎจากหนังสือ | สิ่งที่ต้องทำใน project |
|---|---|---|
| ความไม่แน่นอนของ Sharpe | 756 วัน, Sharpe 1.5 → SE ≈ 0.58, CI 95% ≈ 0.37–2.63 | รายงาน Sharpe พร้อม CI เสมอ ไม่ใช่ตัวเลขเดี่ยว |
| Multiple testing | ทดสอบ 5,000 ชุด → false positive คาด ≈ 250; ใช้ Bonferroni / Benjamini–Hochberg | **นับจำนวนชุด parameter ที่ optimize** ไว้ใน log; ใช้ Deflated Sharpe |
| Winner's curse | Sharpe ของตัวที่ชนะสูงเกินจริง ≈ 2.5τ (τ = SE ของแต่ละค่า) | optimize บน train เท่านั้น แล้วยืนยันบนข้อมูลที่ไม่เคยแตะ |
| CV | ห้าม random K-fold; test ต้องอยู่หลัง train เสมอ; preprocess ใน fold | walk-forward (expanding/rolling) ใน MT5 Strategy Tester + forward test |
| Purge / Embargo | ตัด train sample ที่ label ช่วงเวลาซ้อนกับ test + embargo หลัง test | เว้นช่วงระหว่าง in-sample กับ out-of-sample ≥ horizon ของ trade |
| Fold results | เก็บ fold ที่ fail ไว้; รายงานทั้ง pooled path และการกระจายของ fold | backtester agent ต้องรายงานราย fold ไม่ใช่แค่เฉลี่ย |
| Accuracy ≠ alpha | วัดด้วย net P&L, turnover, risk, capacity | ตัดสิน EA ด้วย profit factor หลัง spread/commission/slippage |
| Half-life (mean reversion) | `h = ln(0.5)/ln|φ|`; ใกล้ φ=1 ประมาณไม่แม่น → รายงานเป็นช่วง | ถ้าทำ mean-reversion/grid: ประมาณ half-life เป็น interval, ใช้กำหนด holding time |
| Stationarity | ทดสอบความนิ่งของ *spread/residual/forecast error* ไม่ใช่ราคาดิบ | เช็กเฉพาะ series ที่กลยุทธ์พึ่งพาจริง |
| Drift ตอน live | ลำดับ monitor: ความครบ/ถูกต้องของข้อมูล → distribution ของ feature → event rate → calibration → loss → net P&L | EA ต้องมี health check ข้อมูล และหยุด/ลด lot เมื่อ drift ต่อเนื่อง |

## 3. Risk & Sizing (บท 9) → `RiskManager.mqh`

- **Position sizing:** Kelly แบบ *fractional* เท่านั้น คำนวณจาก predictive distribution (รวม parameter uncertainty)
  ประมาณ `f ≈ μ / (σ² + μ²)`; ต้องมี cap ของ leverage/liquidity/drawdown และเช็คว่า `1 + f·R > 0` เสมอ
  (กฎโปรเจกต์: lot จาก % ของ balance ยังคงบังคับ — ใช้ Kelly เป็นเพดานบนเท่านั้น)
- **Drawdown:** `D_t = 1 − W_t / max(W_u)`; MaxDD จากประวัติเดียวคือ sample เดียว →
  ประเมินด้วย block bootstrap, รายงาน **time under water** ด้วย; ตั้ง threshold หยุดเทรด
- **Tail risk:** ใช้ Expected Shortfall คู่กับ VaR (VaR เป็นแค่ quantile; ES เฉลี่ยส่วนหาง)
- **Turnover / no-trade region:** ใช้ hysteresis (threshold เข้า ≠ ออก) กัน signal สั่นแล้วเปิด-ปิดซ้ำ
- **หลายสัญลักษณ์:** ระวัง correlation กระโดดช่วงวิกฤต (XAUUSD/US30/BTC) — ใส่ cap รวมของ exposure

## 4. Execution (บท 10) → `Strategy.mqh` / order layer

- Market vs limit: เลือกตามต้นทุน spread เทียบ risk ที่ไม่ถูก fill
- วัดต้นทุนด้วย implementation shortfall (decision price → fill price) บันทึกทุก fill
- ห้ามอ้าง slippage เป็นสาเหตุเดียว; เก็บ timestamp ทุกขั้นเพื่อ TCA ภายหลัง

## 5. สถาปัตยกรรมระบบ (บท 12) → โครงสร้าง EA และ backtest

1. **Event-driven + clock ชัดเจน:** ทุกการเปลี่ยนสถานะเป็น event ที่ไม่แก้ไขได้ มี timestamp, priority, sequence;
   ลำดับ: market data → feature → signal → order → fill → accounting; latency = event ในอนาคต
2. **Order lifecycle เป็น state machine:** new → ack → partial → filled / canceled / rejected / expired;
   invariant: quantity conserved, terminal state แล้วห้ามเปลี่ยน; OCO cancel เมื่อ sibling fill เต็ม
   → ตรงกับกฎ "SL/TP ทุก order" และ `GetLastError()` ทุกครั้งที่ส่ง order
3. **Pre-trade risk (OMS):** คำนวณ risk *ก่อน/หลัง* ของ order นั้นจริง; hard limit = บล็อก,
   soft limit = ต้องอนุมัติ; ข้อมูล risk เก่า/ไม่ครบ → **fail closed** (ไม่เทรด); override ต้อง append log ไม่ทับผลเดิม
4. **Reproducibility:** input immutable, seed คงที่, hash ของ output, เก็บ version ของ rule/parameter ต่อ trade
5. **Reconciliation:** เทียบ position/cash/NAV ระหว่าง EA กับ broker หลายระดับ (instrument, account, lot);
   ยอดรวมตรงไม่ได้แปลว่าไม่มี break ย่อย
6. **Data quality policy:** นิยามการจัดการ missing/stale tick; แยก "เวลาของข้อมูล" กับ "เวลาที่รู้ข้อมูล" (point-in-time)

## 6. ข้อเสนอการ map เข้ากับไฟล์ใน CLAUDE.md

| ไฟล์ | เพิ่มอะไร |
|---|---|
| `RiskManager.mqh` | fractional Kelly cap, MaxDD + time-under-water, ES-based limit, exposure cap รวม, fail-closed เมื่อข้อมูลผิดปกติ |
| `Logger.mqh` | event log ไม่แก้ไข (timestamp, seq, version ของ parameter), log ต้นทุน fill (decision vs fill price) |
| `Strategy.mqh` | hysteresis entry/exit, ไม่ใช้ข้อมูลหลัง decision time, parameter ที่ผ่าน walk-forward |
| `Utils.mqh` | health check ข้อมูล (stale/missing), order state machine helper |
| `<Project>.mq5` | pre-trade check ก่อน `OrderSend`, reconciliation ตอน OnInit/ทุกช่วงเวลา |
| Backtest process | walk-forward + purge/embargo, รายงาน Sharpe CI, จำนวนชุดที่ทดสอบ, ผลราย fold |

## 7. ข้อควรระวัง

- หนังสือเขียนเพื่อสัมภาษณ์งาน ไม่มีกลยุทธ์ที่กำไรแน่นอน ส่วนนี้คือกรอบ validate/risk/ระบบ
- ตัวเลขตัวอย่าง (เช่น SE 0.58) เป็นกรณีสมมติของหนังสือ ต้องคำนวณใหม่กับข้อมูลจริง
- MT5 Strategy Tester ไม่ได้ทำ purge/embargo ให้ ต้องแบ่งช่วงข้อมูลเองหรือประมวลผลนอก MT5
