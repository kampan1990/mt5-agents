# SMAFibLQ EA

แปลงจาก Pine Script indicator "SMA 1440-720-55-20 + Fib 1.618 + LQ + D&S (200)" เป็น EA บน MT5

## กลยุทธ์ (ประเมินจากแท่งที่ปิดแล้ว ไม่ repaint)
| สัญญาณ | เงื่อนไข | SL | TP |
|---|---|---|---|
| SMA Buy | แท่งแตะ/ตัด SMA1440 หรือ 720 และ close > SMA200 | Low ต่ำสุด N แท่ง (default 10) | SMA20 |
| SMA Sell | แตะ/ตัด SMA1440 หรือ 720 และ close < SMA200 | High สูงสุด N แท่ง | SMA20 |
| Fib Buy | low แตะ/ตัด Fib ext 161.8% ใต้ swing (`high − range×1.618`, 50 แท่ง) แล้วปิดเหนือเส้น | ใต้จุดแตะ − ATR×1.0 | SMA20 (ถ้าไม่อยู่ฝั่งกำไรใช้ RR 1.5) |
| Fib Sell | high แตะ Fib ext `low + range×1.618` แล้วปิดใต้เส้น | เหนือจุดแตะ + ATR×1.0 | เหมือนกัน |

- สัญญาณที่ SL/TP อยู่ผิดฝั่งหรือใกล้กว่า stops level ของโบรกเกอร์ จะถูกข้าม
- **LQ** (Equal High/Low sweep) และ **Demand/Supply 200 แท่ง** เป็นตัวกรองเสริม (ปิดเป็น default เพราะใน indicator เดิมเป็นแค่ภาพ ไม่ได้ใช้ตัดสินสัญญาณ)
- ส่วน Multi-TF SMA และ alerts ของ Pine ไม่ได้แปลง (ไม่จำเป็นสำหรับบอท)

## กลุ่มออเดอร์ + Runner (v1.1)
1 สัญญาณ = N ไม้ทิศเดียวกัน (`InpOrdersPerSignal`, เช่น 4):
- ไม้ที่ 1 = **market** และเป็น **runner** (TP ไกล = ระยะ SL × `InpRunnerRR`)
- ไม้ที่ 2..N = **pending limit** ขั้นละ ATR × `InpPendingSpacingATR` สวนทิศไปทาง SL, TP = SMA20, หมดอายุตาม `InpPendingExpireBars`
- ทุกไม้ใช้ SL เดียวกัน; risk % รวมของกลุ่มถูกแบ่งเท่าๆ กันทุกไม้
- เมื่อไม้ใดไม้หนึ่งในกลุ่มชน TP → runner เลื่อน SL มา **กันหน้าทุน** (+`InpBEBufferPts`), ยกเลิก pending ที่ค้างของกลุ่ม, และ trail ต่อได้ด้วย `InpRunnerTrailATR`
- Buy / Sell แยกกลุ่มกัน ฝั่งเดียวกันเปิดกลุ่มใหม่ได้เมื่อกลุ่มก่อนกันทุนแล้ว (runner กันทุนสะสมได้ไม่เกิน `InpMaxRunnersPerSide` ต่อฝั่ง)
- ตั้ง `InpOrdersPerSignal=1` = ไม้เดียว TP=SMA20 แบบเดิม
- ต้องใช้บัญชี **Hedging** เมื่อ N > 1 · สถานะกลุ่มอ่านจาก comment ของออเดอร์ (`SFL_<id>_<T|R>`) จึงรีสตาร์ท EA ได้โดยไม่เสียสถานะ
- ถ้า lot ขั้นต่ำของโบรกเกอร์เสี่ยงเกิน 2 เท่าของส่วนแบ่งต่อไม้ สัญญาณจะถูกข้ามและมี log บอก (ลด N หรือเพิ่ม risk %)

## Risk (ตามกฎโปรเจกต์)
SL/TP บังคับทุกไม้ · Lot = %balance ÷ ระยะ SL · หยุดและปิดทุกไม้เมื่อ DD จาก peak equity เกิน `InpMaxDrawdown` (จำสถานะไว้ใน GlobalVariable แม้รีสตาร์ท; ตั้ง `InpResetHalt=true` เพื่อรีเซ็ต) · log ทุก event ที่ Experts tab + `MQL5/Files/SMAFibLQ_log.txt`

## ข้อควรระวัง
- SMA1440 ต้องมีแท่งย้อนหลังอย่างน้อย ~1500 แท่งบน TF ที่รัน (ถ้าไม่พอ EA จะไม่เปิดไม้)
- ยังไม่ได้คอมไพล์/ทดสอบใน MetaEditor ในสภาพแวดล้อมนี้ — ให้ Compile (F7) และ backtest ก่อนใช้จริง โดยเฉพาะบน demo
