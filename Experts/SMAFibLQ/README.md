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

## Risk (ตามกฎโปรเจกต์)
SL/TP บังคับทุกไม้ · Lot = %balance ÷ ระยะ SL · หยุดและปิดทุกไม้เมื่อ DD จาก peak equity เกิน `InpMaxDrawdown` (จำสถานะไว้ใน GlobalVariable แม้รีสตาร์ท; ตั้ง `InpResetHalt=true` เพื่อรีเซ็ต) · log ทุก event ที่ Experts tab + `MQL5/Files/SMAFibLQ_log.txt`

## ข้อควรระวัง
- SMA1440 ต้องมีแท่งย้อนหลังอย่างน้อย ~1500 แท่งบน TF ที่รัน (ถ้าไม่พอ EA จะไม่เปิดไม้)
- ยังไม่ได้คอมไพล์/ทดสอบใน MetaEditor ในสภาพแวดล้อมนี้ — ให้ Compile (F7) และ backtest ก่อนใช้จริง โดยเฉพาะบน demo
