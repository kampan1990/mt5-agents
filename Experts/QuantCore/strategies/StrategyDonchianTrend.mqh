//+------------------------------------------------------------------+
//| StrategyDonchianTrend.mqh                                         |
//| QuantCore EA - baseline Donchian breakout trend strategy          |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//|                                                                   |
//| Include ONLY through Strategy.mqh (needs IStrategy defined first).|
//|                                                                   |
//| Entry long : close[1] > highest(high, bars 2..N_entry+1)          |
//| Entry short: close[1] < lowest(low,  bars 2..N_entry+1)           |
//| Exit long  : close[1] < lowest(low,  bars 2..N_exit+1)            |
//| Exit short : close[1] > highest(high, bars 2..N_exit+1)           |
//| N_exit < N_entry gives hysteresis. SL/TP = k x ATR(bar 1).        |
//+------------------------------------------------------------------+
#ifndef QC_STRATEGY_DONCHIAN_MQH
#define QC_STRATEGY_DONCHIAN_MQH

const int QC_DONCHIAN_MIN_ENTRY = 2;    // smallest sensible channel
const int QC_DONCHIAN_WARMUP_PAD = 5;   // extra closed bars beyond the longest lookback

//+------------------------------------------------------------------+
//| CStrategyDonchianTrend                                            |
//+------------------------------------------------------------------+
class CStrategyDonchianTrend : public IStrategy
{
private:
   SStrategyCfg    m_cfg;
   string          m_sym;
   ENUM_TIMEFRAMES m_tf;
   int             m_atr_handle;

   //+---------------------------------------------------------------+
   //| Highest high of closed bars 2..count+1.                        |
   //| Params: count - bars; value - output. Return: false if data    |
   //| is missing.                                                    |
   //+---------------------------------------------------------------+
   bool HighestHigh(const int count, double &value)
   {
      double buf[];
      if(CopyHigh(m_sym, m_tf, 2, count, buf) != count)
         return false;
      value = buf[ArrayMaximum(buf)];
      return true;
   }

   //+---------------------------------------------------------------+
   //| Lowest low of closed bars 2..count+1.                          |
   //| Params: count - bars; value - output. Return: false if data    |
   //| is missing.                                                    |
   //+---------------------------------------------------------------+
   bool LowestLow(const int count, double &value)
   {
      double buf[];
      if(CopyLow(m_sym, m_tf, 2, count, buf) != count)
         return false;
      value = buf[ArrayMinimum(buf)];
      return true;
   }

public:
   CStrategyDonchianTrend(const SStrategyCfg &cfg)
   {
      m_cfg = cfg;
      m_sym = "";
      m_tf = PERIOD_CURRENT;
      m_atr_handle = INVALID_HANDLE;
   }

   virtual ~CStrategyDonchianTrend() { Deinit(); }

   //+---------------------------------------------------------------+
   //| Validate parameters and create the ATR handle.                 |
   //| Params: sym, tf. Return: false on invalid params/handle.       |
   //+---------------------------------------------------------------+
   virtual bool Init(const string sym, const ENUM_TIMEFRAMES tf)
   {
      if(m_cfg.n_entry < QC_DONCHIAN_MIN_ENTRY || m_cfg.n_exit < 1 ||
         m_cfg.n_exit >= m_cfg.n_entry || m_cfg.atr_period < 1 ||
         m_cfg.sl_atr <= 0.0 || m_cfg.tp_atr <= 0.0)
      {
         Print("QuantCore Donchian: invalid parameters");
         return false;
      }
      m_sym = sym;
      m_tf = tf;
      ResetLastError();
      m_atr_handle = iATR(m_sym, m_tf, m_cfg.atr_period);
      if(m_atr_handle == INVALID_HANDLE)
      {
         Print("QuantCore Donchian: iATR failed err=", GetLastError());
         return false;
      }
      return true;
   }

   //+---------------------------------------------------------------+
   //| Release the ATR handle. Return: none.                          |
   //+---------------------------------------------------------------+
   virtual void Deinit()
   {
      if(m_atr_handle != INVALID_HANDLE)
      {
         IndicatorRelease(m_atr_handle);
         m_atr_handle = INVALID_HANDLE;
      }
   }

   //+---------------------------------------------------------------+
   //| Closed bars needed before signals are valid. Return: bars.     |
   //+---------------------------------------------------------------+
   virtual int WarmupBars()
   {
      int longest = MathMax(m_cfg.n_entry, MathMax(m_cfg.n_exit, m_cfg.atr_period));
      return longest + 2 + QC_DONCHIAN_WARMUP_PAD;   // +2: channel starts at bar 2
   }

   //+---------------------------------------------------------------+
   //| Evaluate the last closed bar (index 1) only.                   |
   //| Params: out - signal; has_position, pos_dir - current state.   |
   //| Return: true if out holds an ENTRY or EXIT signal.             |
   //+---------------------------------------------------------------+
   virtual bool OnNewBar(SSignal &out, const bool has_position, const ENUM_SIGNAL_DIR pos_dir)
   {
      ResetSignal(out);

      double close1[];
      if(CopyClose(m_sym, m_tf, 1, 1, close1) != 1)
         return false;
      double c = close1[0];
      datetime bar_time = iTime(m_sym, m_tf, 1);

      // Exit first (uses the shorter channel)
      if(has_position)
      {
         double level = 0.0;
         if(pos_dir == SIG_LONG)
         {
            if(!LowestLow(m_cfg.n_exit, level)) return false;
            if(c < level)
            {
               out.kind = SIGK_EXIT;
               out.dir = SIG_LONG;
               out.decision_time = bar_time;
               out.decision_price = c;
               out.reason = StringFormat("close %.5f < %d-bar low %.5f", c, m_cfg.n_exit, level);
               return true;
            }
         }
         else if(pos_dir == SIG_SHORT)
         {
            if(!HighestHigh(m_cfg.n_exit, level)) return false;
            if(c > level)
            {
               out.kind = SIGK_EXIT;
               out.dir = SIG_SHORT;
               out.decision_time = bar_time;
               out.decision_price = c;
               out.reason = StringFormat("close %.5f > %d-bar high %.5f", c, m_cfg.n_exit, level);
               return true;
            }
         }
         return false;
      }

      // ATR of the last closed bar. Zero/missing => no signal (fail closed)
      if(BarsCalculated(m_atr_handle) < m_cfg.atr_period + 1)
         return false;
      double atr_buf[];
      if(CopyBuffer(m_atr_handle, 0, 1, 1, atr_buf) != 1)
         return false;
      double atr = atr_buf[0];
      if(atr <= 0.0 || !MathIsValidNumber(atr))
         return false;

      // Volatility filter (0 = disabled)
      double point = SymbolInfoDouble(m_sym, SYMBOL_POINT);
      if(point <= 0.0)
         return false;
      double atr_pts = atr / point;
      if(m_cfg.atr_min_pts > 0.0 && atr_pts < m_cfg.atr_min_pts)
         return false;
      if(m_cfg.atr_max_pts > 0.0 && atr_pts > m_cfg.atr_max_pts)
         return false;

      double hh = 0.0, ll = 0.0;
      if(!HighestHigh(m_cfg.n_entry, hh) || !LowestLow(m_cfg.n_entry, ll))
         return false;

      ENUM_SIGNAL_DIR dir = SIG_NONE;
      if(c > hh)
         dir = SIG_LONG;
      else if(m_cfg.allow_short && c < ll)
         dir = SIG_SHORT;
      if(dir == SIG_NONE)
         return false;

      out.kind = SIGK_ENTRY;
      out.dir = dir;
      out.sl_distance = m_cfg.sl_atr * atr;
      out.tp_distance = m_cfg.tp_atr * atr;
      out.edge_mu = 0.0;       // no validated edge estimate yet => Kelly cap inactive
      out.edge_sigma = 0.0;
      out.decision_time = bar_time;
      out.decision_price = c;
      out.reason = (dir == SIG_LONG)
                   ? StringFormat("close %.5f > %d-bar high %.5f atr=%.5f", c, m_cfg.n_entry, hh, atr)
                   : StringFormat("close %.5f < %d-bar low %.5f atr=%.5f", c, m_cfg.n_entry, ll, atr);
      return true;
   }

   virtual string Name() { return "DonchianTrend"; }

   //+---------------------------------------------------------------+
   //| Hash of all strategy parameters. Return: hex string.           |
   //+---------------------------------------------------------------+
   virtual string ParamHash()
   {
      return HashString(StringFormat("DONCHIAN|%d|%d|%d|%.4f|%.4f|%.2f|%.2f|%d",
                        m_cfg.n_entry, m_cfg.n_exit, m_cfg.atr_period, m_cfg.sl_atr, m_cfg.tp_atr,
                        m_cfg.atr_min_pts, m_cfg.atr_max_pts, (int)m_cfg.allow_short));
   }

   virtual int ParamSetCount() { return m_cfg.param_set_count; }
};

#endif // QC_STRATEGY_DONCHIAN_MQH
