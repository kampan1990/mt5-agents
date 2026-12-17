# DivRegime EA

พอร์ตจาก Pine Script "Divergence Regime & Entry Filter" (TradingView) เป็น EA สำหรับ MT5

## Logic
- RSI + pivot (ซ้าย/ขวา = `InpPivotLength`) ตรวจ **hidden divergence**
  - Hidden bull: pivot low สูงขึ้น แต่ RSI ต่ำลง → BUY เมื่อ Fast EMA > Slow EMA และ Slow EMA ชี้ขึ้น
  - Hidden bear: กลับด้านสำหรับ SELL
- `InpRequireClose`: แท่งยืนยันต้องปิดเลย Fast EMA
- Regular divergence = log warning เท่านั้น ไม่เข้าเทรด
- ตัดสินจากแท่งที่ **ปิดแล้ว** เข้า market ที่แท่งถัดไป (Pine pivot ยืนยันช้า `InpPivotLength` แท่งเสมอ)

## Risk (ตามกฎโปรเจกต์)
- SL = ATR x `InpSlAtrMult`, TP = SL x `InpRewardRisk` (บังคับทุก order)
- Lot จาก % ของ balance; ถ้า lot ขั้นต่ำเสี่ยงเกินกำหนดจะข้ามไม้
- Max drawdown จาก peak equity, daily loss limit, max trades, spread filter
- Log ลง Experts tab + `MQL5/Files/DivRegime_log.txt`

## ข้อจำกัด
- ยังไม่ได้ compile/backtest — ต้อง compile ใน MetaEditor และ Strategy Tester ก่อนใช้จริง
- Tie ของ pivot (ราคาเท่ากัน) อาจต่างจาก Pine เล็กน้อย
- ใช้เวลาแท่งปิดของ timeframe ที่แนบกราฟ
