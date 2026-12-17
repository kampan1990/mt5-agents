//+------------------------------------------------------------------+
//| Logger.mqh                                                        |
//| DivRegime EA - Logging (Experts tab + ไฟล์ใน MQL5/Files)           |
//| Version: 1.0.0                                                    |
//+------------------------------------------------------------------+
#property strict
#ifndef DIVREGIME_LOGGER_MQH
#define DIVREGIME_LOGGER_MQH

string g_logFile   = "DivRegime_log.txt";
bool   g_logToFile = true;

//--- ตั้งค่าว่าจะเขียน log ลงไฟล์หรือไม่
void LogInit(const bool toFile)
{
   g_logToFile = toFile;
}

//--- บันทึกข้อความ (ทุก trade event ต้องผ่านฟังก์ชันนี้)
void Log(const string msg)
{
   string line = TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + " | " + msg;
   Print("[DivRegime] ", msg);
   if(!g_logToFile) return;
   int h = FileOpen(g_logFile, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   FileWriteString(h, line + "\r\n");
   FileClose(h);
}

//--- บันทึก error พร้อม GetLastError() แล้วเคลียร์ค่า
void LogError(const string where)
{
   int err = GetLastError();
   Log("ERROR in " + where + " | GetLastError=" + IntegerToString(err));
   ResetLastError();
}

#endif
