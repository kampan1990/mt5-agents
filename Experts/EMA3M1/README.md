# EMA3M1 — EMA 1440/720/55 บน M1 + Profit Lock ขั้นบันได

ใช้งานบนกราฟ **M1** (EA ดึง EMA/ATR จาก M1 เสมอ) ยังไม่ได้คอมไพล์/เทสต์ใน MetaEditor — ให้ Compile + Backtest ก่อนใช้จริง

## Logic เข้าออเดอร์ (ประเมินที่แท่ง M1 ที่ปิดแล้วเท่านั้น = รอคอนเฟิร์ม)
- **Bounce**: ไส้เทียนแตะกำแพง EMA720/1440 (ระยะ ≤ `InpTouchATR`×ATR) แล้วปิดกลับฝั่งเดิม + แท่งสีตามทิศ
- **Pullback**: EMA เรียง 55>720>1440 (ขาขึ้น) หรือกลับกัน และห่างกัน ≥ `InpMinGapATR`×ATR → ราคาย่อแตะ EMA55 แล้วปิดกลับตามเทรนด์
- **Sideways filter**: |EMA55−EMA1440| < `InpSqueezeATR`×ATR → ไม่เทรด; มี filter spread และ cooldown

## ความเสี่ยง (กฎบังคับ)
SL = ATR×`InpSLATR`, TP = SL×`InpTPRatio` ทุกไม้ · lot จาก % balance · หยุดเทรด+ปิดทุกไม้เมื่อ drawdown จาก equity สูงสุดเกิน `InpMaxDrawdownPct` (จำสถานะผ่าน GlobalVariable; ตั้ง `InpResetHalt=true` เพื่อเริ่มใหม่) · log ทุก event ที่ Experts tab และ `MQL5/Files/EMA3M1_log.txt`

## Profit Lock ขั้นบันได (หน่วย points)
| พารามิเตอร์ | ความหมาย |
|---|---|
| `InpLockStartPts` | กำไรวิ่งถึงเท่านี้ → เริ่มล็อก |
| `InpLockFirstPts` | ล็อกครั้งแรก: SL = ราคาเข้า ± เท่านี้ |
| `InpLockStepPts` | ทุกๆ ราคาวิ่งเพิ่มเท่านี้ ... |
| `InpLockStepGainPts` | ... เลื่อน SL ตามอีกเท่านี้ (ต้อง ≤ Step) |

ตัวอย่าง (ค่าเริ่มต้น 300/100/150/100, BUY ที่ 2000.00 บน XAUUSD, 1 point = 0.01):
กำไร +300 → SL 2001.00 · +450 → 2002.00 · +600 → 2003.00 · +750 → 2004.00 … SL ขยับทางกำไรอย่างเดียว ไม่ถอย
**ค่า points ต้องปรับตามสัญลักษณ์/ATR** (XAUUSD, US30, BTCUSD ขนาด point ต่างกันมาก) — ปรับให้ Start ≈ 1×SL, TP ตั้งไว้ไกลเพื่อให้บันไดทำงาน
