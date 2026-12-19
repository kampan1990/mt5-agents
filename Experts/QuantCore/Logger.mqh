//+------------------------------------------------------------------+
//| Logger.mqh                                                        |
//| QuantCore EA - append-only event log (CSV) with sequence numbers  |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//+------------------------------------------------------------------+
#ifndef QC_LOGGER_MQH
#define QC_LOGGER_MQH

#include "Types.mqh"
#include "Utils.mqh"

const string QC_LOG_HEADER = "run_id,seq,server_time,local_time,event,symbol,magic,param_hash,rule_version,payload,prev_hash";
const string QC_HASH_GENESIS = "00000000";

//--- Logger state (file-scope; one logger per EA instance)
bool   g_log_init       = false;
bool   g_log_to_file    = false;
bool   g_log_chain      = false;
bool   g_log_ok         = true;       // false after a failed write => callers must fail closed
int    g_log_handle     = INVALID_HANDLE;
ulong  g_log_seq        = 0;
string g_log_run_id     = "";
string g_log_param_hash = "";
string g_log_rule_ver   = "";
string g_log_symbol     = "";
long   g_log_magic      = 0;
string g_log_prev_hash  = QC_HASH_GENESIS;

//+------------------------------------------------------------------+
//| Open the log file in append mode.                                 |
//| Params: runId, paramHash, ruleVersion - written on every line;    |
//|         symbol, magic - identity; toFile - write CSV file;        |
//|         hashChain - add hash of previous line (tamper-evident).   |
//| Return: false if the file cannot be opened (caller must not trade)|
//+------------------------------------------------------------------+
bool LogInit(const string runId, const string paramHash, const string ruleVersion,
             const string symbol, const long magic, const bool toFile, const bool hashChain)
{
   g_log_run_id     = runId;
   g_log_param_hash = paramHash;
   g_log_rule_ver   = ruleVersion;
   g_log_symbol     = symbol;
   g_log_magic      = magic;
   g_log_to_file    = toFile;
   g_log_chain      = hashChain;
   g_log_seq        = 0;
   g_log_prev_hash  = QC_HASH_GENESIS;
   g_log_ok         = true;

   if(toFile)
   {
      string fname = StringFormat("QuantCore_%s_%I64d.csv", symbol, magic);
      ResetLastError();
      g_log_handle = FileOpen(fname, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
      if(g_log_handle == INVALID_HANDLE)
      {
         Print("QuantCore: cannot open log file ", fname, " err=", GetLastError());
         g_log_ok   = false;
         g_log_init = false;
         return false;
      }
      FileSeek(g_log_handle, 0, SEEK_END);   // append only, never overwrite
      if(FileSize(g_log_handle) == 0)
      {
         if(FileWriteString(g_log_handle, QC_LOG_HEADER + "\r\n") == 0)
         {
            Print("QuantCore: cannot write log header err=", GetLastError());
            FileClose(g_log_handle);
            g_log_handle = INVALID_HANDLE;
            g_log_ok   = false;
            g_log_init = false;
            return false;
         }
      }
   }
   g_log_init = true;
   return true;
}

//+------------------------------------------------------------------+
//| Is the log usable? false => RiskManager blocks all new trades.    |
//| Return: true if the last write succeeded (or file logging is off).|
//+------------------------------------------------------------------+
bool LogIsHealthy()
{
   return (g_log_init && g_log_ok);
}

//+------------------------------------------------------------------+
//| Append one event. Never rewrites old lines (corrections are new   |
//| EV_CORRECTION events). Commas/newlines in payload are sanitized.  |
//| Params: type - event type; payload_kv - "k=v|k=v" text.           |
//| Return: none.                                                     |
//+------------------------------------------------------------------+
void LogEvent(const ENUM_EVENT_TYPE type, const string payload_kv)
{
   string payload = payload_kv;
   StringReplace(payload, ",", ";");
   StringReplace(payload, "\r", " ");
   StringReplace(payload, "\n", " ");

   g_log_seq++;
   string prev = g_log_chain ? g_log_prev_hash : "";
   string line = StringFormat("%s,%I64u,%s,%s,%s,%s,%I64d,%s,%s,%s,%s",
                              g_log_run_id, g_log_seq,
                              TimeToString(TimeTradeServer(), TIME_DATE | TIME_SECONDS),
                              TimeToString(TimeLocal(), TIME_DATE | TIME_SECONDS),
                              EventName(type), g_log_symbol, g_log_magic,
                              g_log_param_hash, g_log_rule_ver, payload, prev);

   if(g_log_to_file && g_log_handle != INVALID_HANDLE)
   {
      ResetLastError();
      if(FileWriteString(g_log_handle, line + "\r\n") == 0)
      {
         g_log_ok = false;   // fail closed: trading is blocked until restart
         Print("QuantCore: log write failed err=", GetLastError());
      }
      else
         FileFlush(g_log_handle);
   }
   if(g_log_chain)
      g_log_prev_hash = HashString(line);

   bool important = (type == EV_INIT || type == EV_KILL || type == EV_ERROR || type == EV_DEINIT ||
                     type == EV_OVERRIDE || type == EV_RECONCILE);
   if(!MQLInfoInteger(MQL_TESTER) || important)
      Print("QC ", EventName(type), " ", payload);
}

//+------------------------------------------------------------------+
//| Log an error. Callers capture GetLastError() right after the call |
//| that failed and pass it in (calling it here would be too late).   |
//| Params: where - location text; code - retcode or error code;      |
//|         detail - extra text (may include GetLastError value).     |
//| Return: none.                                                     |
//+------------------------------------------------------------------+
void LogError(const string where, const int code, const string detail = "")
{
   LogEvent(EV_ERROR, StringFormat("where=%s|code=%d|detail=%s", where, code, detail));
}

//+------------------------------------------------------------------+
//| Flush buffered log data to disk. Return: none.                    |
//+------------------------------------------------------------------+
void LogFlush()
{
   if(g_log_handle != INVALID_HANDLE)
      FileFlush(g_log_handle);
}

//+------------------------------------------------------------------+
//| Close the log file. Return: none.                                 |
//+------------------------------------------------------------------+
void LogClose()
{
   if(g_log_handle != INVALID_HANDLE)
   {
      FileClose(g_log_handle);
      g_log_handle = INVALID_HANDLE;
   }
   g_log_init = false;
}

#endif // QC_LOGGER_MQH
