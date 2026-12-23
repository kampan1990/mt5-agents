//+------------------------------------------------------------------+
//| Logger.mqh - log ลง Experts tab และไฟล์ MQL5/Files                   |
//+------------------------------------------------------------------+
#property strict

string g_logFile = "";

void LogInit()
{
   g_logFile = "RangeBreakout_" + _Symbol + "_" + IntegerToString(MagicNumber) + ".log";
}

void Log(const string msg)
{
   Print("[RB] ", msg);
   if(g_logFile == "")
      return;
   int h = FileOpen(g_logFile, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
      return;
   FileSeek(h, 0, SEEK_END);
   FileWriteString(h, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + " | " + msg + "\r\n");
   FileClose(h);
}
