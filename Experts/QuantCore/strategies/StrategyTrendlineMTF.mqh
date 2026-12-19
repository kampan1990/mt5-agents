//+------------------------------------------------------------------+
//| StrategyTrendlineMTF.mqh                                          |
//| QuantCore EA - multi timeframe trendline strategy                 |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//|                                                                   |
//| Include ONLY through Strategy.mqh (needs IStrategy defined first).|
//| The EA timeframe (InpTimeframe) MUST be M5 = trigger timeframe.   |
//|                                                                   |
//| H1 = direction, M15 = trendline / zone, M5 = entry trigger.       |
//| Decisions use CLOSED bars only (index >= 1, bar 0 never read).    |
//|                                                                   |
//| DEFINITIONS (deterministic)                                       |
//|  Swing: fractal of N bars each side with strict comparison. A     |
//|    swing at series index i exists only if i >= N+1, so it is      |
//|    confirmed after N later closed bars (no look-ahead).           |
//|  H1 trend up  : last 2 swing highs rising AND last 2 swing lows   |
//|    rising (down = mirrored).                                      |
//|  Trendline: straight line through two M15 swing lows (A older,    |
//|    B newer, B > A for an up line); no least-squares: 2 points.    |
//|    Line is "intact" while no M15 close is below line - tol*ATR.   |
//|  ATR: simple mean of true range of M15 bars 1..period.            |
//|  Zone: mode 1 = the line itself; it is a "confluence" zone when   |
//|    an older M15 swing low lies within zone_atr*ATR of the line    |
//|    at the pullback low (then zone/entry limits are relaxed).      |
//|    Mode 2 = band between the line and swing low B at the break.   |
//|  All code works in a "view" s (+1 up-line side, -1 mirrored by    |
//|  negating and swapping high/low), so one routine serves both      |
//|  trade directions.                                                |
//|                                                                   |
//| MODE 1 bounce (trade direction = s, view s):                      |
//|  H1 trend s; M15 rising line from last 2 swing lows, intact; the  |
//|  lowest M5 low in the last pullback_bars bars lies within         |
//|  [-tol, +zone] ATR of the line; the newest M5 minor swing high    |
//|  older than that low is broken by the close of bar 1 (and not    |
//|  broken by any closed bar before); entry close within max_entry   |
//|  ATR of the line. SL = pullback low - buf; TP = next M15 swing    |
//|  level (else fallback RR); reject if RR < min_rr.                 |
//| MODE 2 break + retest (trade direction = -s, view s):             |
//|  H1 is NOT trending s; the newest M15 higher-low pair (A,B) gives |
//|  the line; the first M15 close below BOTH line and B (by tol)     |
//|  within break_max_bars is the structure break (a line-only break  |
//|  is ignored); M5 bars after the break must have retested the zone |
//|  (high >= zone low - zone ATR) without any M5 close above zone    |
//|  top + tol; the newest M5 minor swing low older than the retest   |
//|  high is broken by the close of bar 1. SL = retest high + buf.    |
//+------------------------------------------------------------------+
#ifndef QC_STRATEGY_TRENDLINE_MTF_MQH
#define QC_STRATEGY_TRENDLINE_MTF_MQH

const int    QC_TL_H1_BARS     = 150;   // H1 bars copied (bar 0 included)
const int    QC_TL_M15_BARS    = 400;   // M15 bars copied (bar 0 included)
const int    QC_TL_MAX_SWINGS  = 10;    // swings collected per scan (newest first)
const int    QC_TL_PAIR_SCAN   = 4;     // newest swing lows scanned for a rising pair (mode 2)
const int    QC_TL_M5_PAD      = 20;    // extra M5 bars beyond the longest lookback
const double QC_TL_MIN_SL_ATR  = 0.3;   // reject stops tighter than this (x ATR M15)
const double QC_TL_MAX_SL_ATR  = 4.0;   // reject stops wider than this (x ATR M15)

//--- A trendline through two swing points (view prices)
struct STLLine
{
   int      ia;      // series index of older point
   int      ib;      // series index of newer point
   double   pa;
   double   pb;
   datetime ta;
   datetime tb;
   double   slope;   // view price per second
};

//+------------------------------------------------------------------+
//| View accessors. s = +1 raw prices; s = -1 mirrored (high/low      |
//| swapped and negated). Params: r - series rates, i - index.        |
//+------------------------------------------------------------------+
double TL_Hi(const MqlRates &r[], const int i, const int s) { return (s > 0) ? r[i].high : -r[i].low; }
double TL_Lo(const MqlRates &r[], const int i, const int s) { return (s > 0) ? r[i].low : -r[i].high; }
double TL_Cl(const MqlRates &r[], const int i, const int s) { return (double)s * r[i].close; }

//+------------------------------------------------------------------+
//| Collect confirmed fractal swings, newest first.                   |
//| Params: r, count - series rates; n - bars each side; s - view;    |
//|   want_high - swing highs (true) or lows (false); maxn - limit;   |
//|   idx - output series indices. Return: number found.              |
//| Only indices i in [n+1, count-1-n] qualify (confirmed, closed).   |
//+------------------------------------------------------------------+
int TL_CollectSwings(const MqlRates &r[], const int count, const int n, const int s,
                     const bool want_high, const int maxn, int &idx[])
{
   ArrayResize(idx, 0);
   int found = 0;
   for(int i = n + 1; i + n < count && found < maxn; i++)
   {
      double v = want_high ? TL_Hi(r, i, s) : TL_Lo(r, i, s);
      bool ok = true;
      for(int k = 1; k <= n && ok; k++)
      {
         double a = want_high ? TL_Hi(r, i - k, s) : TL_Lo(r, i - k, s);
         double b = want_high ? TL_Hi(r, i + k, s) : TL_Lo(r, i + k, s);
         if(want_high)
            ok = (v > a && v > b);
         else
            ok = (v < a && v < b);
      }
      if(ok)
      {
         ArrayResize(idx, found + 1);
         idx[found] = i;
         found++;
      }
   }
   return found;
}

//+------------------------------------------------------------------+
//| Trend test in view s: last two swing highs AND last two swing     |
//| lows are both rising in that view (s=+1 uptrend, s=-1 downtrend). |
//| Return: true if the trend holds; false also when data is short.   |
//+------------------------------------------------------------------+
bool TL_TrendIs(const MqlRates &r[], const int count, const int n, const int s)
{
   int hi[], lo[];
   if(TL_CollectSwings(r, count, n, s, true, 2, hi) < 2) return false;
   if(TL_CollectSwings(r, count, n, s, false, 2, lo) < 2) return false;
   return (TL_Hi(r, hi[0], s) > TL_Hi(r, hi[1], s) && TL_Lo(r, lo[0], s) > TL_Lo(r, lo[1], s));
}

//+------------------------------------------------------------------+
//| Build a rising line (view s) through swing lows ia (older) and    |
//| ib (newer). Return: false if not rising or times invalid.         |
//+------------------------------------------------------------------+
bool TL_BuildLine(const MqlRates &r[], const int ia, const int ib, const int s, STLLine &L)
{
   if(ia <= ib) return false;
   L.ia = ia;
   L.ib = ib;
   L.pa = TL_Lo(r, ia, s);
   L.pb = TL_Lo(r, ib, s);
   L.ta = r[ia].time;
   L.tb = r[ib].time;
   if(L.pb <= L.pa || L.tb <= L.ta) return false;
   L.slope = (L.pb - L.pa) / (double)(L.tb - L.ta);
   return true;
}

//+------------------------------------------------------------------+
//| Line value (view price) at time t. Return: price.                 |
//+------------------------------------------------------------------+
double TL_LineAt(const STLLine &L, const datetime t)
{
   return L.pb + L.slope * (double)((long)t - (long)L.tb);   // signed: datetime is unsigned, t < tb must not wrap
}

//+------------------------------------------------------------------+
//| ATR = simple mean of true range of bars 1..period (needs         |
//| period+2 bars). Return: false if data short or ATR not positive.  |
//+------------------------------------------------------------------+
bool TL_ATR(const MqlRates &r[], const int count, const int period, double &atr)
{
   if(count < period + 2) return false;
   double sum = 0.0;
   for(int i = 1; i <= period; i++)
   {
      double pc = r[i + 1].close;
      double tr = MathMax(r[i].high - r[i].low, MathMax(MathAbs(r[i].high - pc), MathAbs(r[i].low - pc)));
      sum += tr;
   }
   atr = sum / (double)period;
   return (MathIsValidNumber(atr) && atr > 0.0);
}

//+------------------------------------------------------------------+
//| CStrategyTrendlineMTF                                             |
//+------------------------------------------------------------------+
class CStrategyTrendlineMTF : public IStrategy
{
private:
   STrendlineCfg m_cfg;
   string        m_sym;
   MqlRates      m_h1[];
   MqlRates      m_m15[];
   MqlRates      m_m5[];
   int           m_n_h1;
   int           m_n_15;
   int           m_n_5;
   int           m_sec15;
   int           m_sec5;
   bool          m_ready;

   //+---------------------------------------------------------------+
   //| Copy H1/M15/M5 rates (series order). Return: false if any      |
   //| copy returns fewer bars than requested (fail closed).          |
   //+---------------------------------------------------------------+
   bool LoadRates()
   {
      ResetLastError();
      if(CopyRates(m_sym, PERIOD_H1, 0, m_n_h1, m_h1) != m_n_h1) return false;
      if(CopyRates(m_sym, PERIOD_M15, 0, m_n_15, m_m15) != m_n_15) return false;
      if(CopyRates(m_sym, PERIOD_M5, 0, m_n_5, m_m5) != m_n_5) return false;
      if(m_m5[1].time <= 0 || m_m15[1].time <= 0 || m_h1[1].time <= 0) return false;
      // Fail closed if a higher timeframe has not rolled to the current M5 bar yet (bar 1 would be a partial bar)
      long t5 = (long)m_m5[0].time;
      if(t5 < (long)m_m15[0].time || t5 >= (long)m_m15[0].time + m_sec15) return false;
      if(t5 < (long)m_h1[0].time  || t5 >= (long)m_h1[0].time + PeriodSeconds(PERIOD_H1)) return false;
      return true;
   }

   //+---------------------------------------------------------------+
   //| Validate stop/target geometry and fill the signal.             |
   //| Params: out; dir - trade direction; sl_dist - stop distance;   |
   //|  tgt_dist - distance to next S-R level (<=0 = none);           |
   //|  atr - M15 ATR; why - reason text. Return: true if filled.     |
   //+---------------------------------------------------------------+
   bool Finish(SSignal &out, const ENUM_SIGNAL_DIR dir, const double sl_dist,
               const double tgt_dist, const double atr, const string why)
   {
      if(!MathIsValidNumber(sl_dist) || sl_dist < QC_TL_MIN_SL_ATR * atr || sl_dist > QC_TL_MAX_SL_ATR * atr)
         return false;
      double tp_dist = tgt_dist;
      if(tp_dist > 0.0)
      {
         if(tp_dist < m_cfg.min_rr * sl_dist) return false;   // next level too close for min RR
      }
      else
         tp_dist = m_cfg.fallback_rr * sl_dist;
      if(tp_dist <= 0.0) return false;

      out.kind           = SIGK_ENTRY;
      out.dir            = dir;
      out.sl_distance    = sl_dist;
      out.tp_distance    = tp_dist;
      out.edge_mu        = 0.0;   // no validated edge estimate => Kelly cap inactive
      out.edge_sigma     = 0.0;
      out.decision_time  = m_m5[1].time;
      out.decision_price = m_m5[1].close;
      out.reason         = StringFormat("%s|rr=%.2f|tp=%s|atr15=%.5f", why, tp_dist / sl_dist,
                                        (tgt_dist > 0.0 ? "level" : "fallback"), atr);
      return true;
   }

   //+---------------------------------------------------------------+
   //| Mode 1: bounce off a rising line (view s), trade direction s.  |
   //| Params: s - view/direction (+1 long, -1 short); atr; out.      |
   //| Return: true if an ENTRY was produced.                         |
   //+---------------------------------------------------------------+
   bool TryBounce(const int s, const double atr, SSignal &out)
   {
      if(!TL_TrendIs(m_h1, m_n_h1, m_cfg.swing_n, s)) return false;

      int lows[];
      int nl = TL_CollectSwings(m_m15, m_n_15, m_cfg.swing_n, s, false, QC_TL_MAX_SWINGS, lows);
      if(nl < 2) return false;
      STLLine L;
      if(!TL_BuildLine(m_m15, lows[1], lows[0], s, L)) return false;

      // Line must be intact: no M15 close below the line (tolerance) since swing B
      double tol = m_cfg.tol_atr * atr;
      for(int j = L.ib - 1; j >= 1; j--)
      {
         if(TL_Cl(m_m15, j, s) < TL_LineAt(L, m_m15[j].time + m_sec15) - tol)
            return false;
      }

      // Pullback low: lowest M5 low in the last pullback_bars closed bars (most recent on ties)
      int    W  = m_cfg.pullback_bars;
      int    p  = 1;
      double pl = TL_Lo(m_m5, 1, s);
      for(int i = 2; i <= W; i++)
      {
         double v = TL_Lo(m_m5, i, s);
         if(v < pl) { pl = v; p = i; }
      }
      double line_p = TL_LineAt(L, m_m5[p].time);

      // Confluence: an older M15 swing low (not A, not B) near the line at the pullback
      bool   conf = false;
      double conf_lvl = 0.0;
      for(int q = 2; q < nl; q++)
      {
         double lv = TL_Lo(m_m15, lows[q], s);
         if(MathAbs(lv - line_p) <= m_cfg.zone_atr * atr) { conf = true; conf_lvl = lv; break; }
      }
      double relax = conf ? m_cfg.confluence_relax : 1.0;

      double dist = pl - line_p;                       // >0 above the line
      if(dist < -tol || dist > m_cfg.zone_atr * atr * relax) return false;

      double c1 = TL_Cl(m_m5, 1, s);
      double entry_dist = c1 - TL_LineAt(L, m_m5[1].time + m_sec5);
      if(entry_dist > m_cfg.max_entry_atr * atr * relax) return false;

      // Trigger: close of bar 1 breaks the newest minor swing high older than the pullback low
      int mh[];
      int nm = TL_CollectSwings(m_m5, m_n_5, m_cfg.minor_n, s, true, QC_TL_MAX_SWINGS, mh);
      int mi = -1;
      for(int k = 0; k < nm; k++)
         if(mh[k] > p) { mi = mh[k]; break; }
      if(mi < 0 || mi - p > W) return false;
      double mprice = TL_Hi(m_m5, mi, s);
      if(!(c1 > mprice)) return false;
      for(int j = 2; j < mi; j++)                      // not already broken by an earlier closed bar
         if(TL_Cl(m_m5, j, s) > mprice) return false;

      // Stop and target
      double sl_level = pl - m_cfg.sl_buf_atr * atr;
      double sl_dist  = c1 - sl_level;
      int hs[];
      int nh = TL_CollectSwings(m_m15, m_n_15, m_cfg.swing_n, s, true, QC_TL_MAX_SWINGS, hs);
      double best = DBL_MAX;
      for(int k = 0; k < nh; k++)
      {
         double v = TL_Hi(m_m15, hs[k], s);
         if(v > c1 && v < best) best = v;
      }
      double tgt_dist = (best < DBL_MAX) ? best - c1 : 0.0;

      string why = StringFormat("MODE1_BOUNCE %s|line A=%s@%.5f B=%s@%.5f|pullback_low=%.5f|zone=%s%s|minor_swing=%.5f@%s",
                                DirName((ENUM_SIGNAL_DIR)s),
                                TimeToString(L.ta, TIME_DATE | TIME_MINUTES), (double)s * L.pa,
                                TimeToString(L.tb, TIME_DATE | TIME_MINUTES), (double)s * L.pb,
                                (double)s * pl,
                                StringFormat("line@%.5f", (double)s * line_p),
                                conf ? StringFormat("+SR@%.5f", (double)s * conf_lvl) : "",
                                (double)s * mprice, TimeToString(m_m5[mi].time, TIME_DATE | TIME_MINUTES));
      return Finish(out, (ENUM_SIGNAL_DIR)s, sl_dist, tgt_dist, atr, why);
   }

   //+---------------------------------------------------------------+
   //| Mode 2: break of a rising line AND swing low B (view s), then  |
   //| retest and failure. Trade direction is -s.                     |
   //| Params: s - view of the broken line (+1 up-line broken => SHORT|
   //|   trade); atr; out. Return: true if an ENTRY was produced.     |
   //+---------------------------------------------------------------+
   bool TryBreakRetest(const int s, const double atr, SSignal &out)
   {
      // H1 must not be trending in the direction of the broken line
      if(TL_TrendIs(m_h1, m_n_h1, m_cfg.swing_n, s)) return false;

      int lows[];
      int nl = TL_CollectSwings(m_m15, m_n_15, m_cfg.swing_n, s, false, QC_TL_MAX_SWINGS, lows);
      int ia = -1, ib = -1;
      for(int i = 0; i + 1 < nl && i < QC_TL_PAIR_SCAN; i++)
      {
         if(TL_Lo(m_m15, lows[i], s) > TL_Lo(m_m15, lows[i + 1], s))
         {
            ib = lows[i];
            ia = lows[i + 1];
            break;
         }
      }
      if(ib < 0) return false;
      STLLine L;
      if(!TL_BuildLine(m_m15, ia, ib, s, L)) return false;

      // First M15 close below BOTH the line and swing low B (structure break, not just the slope)
      double tol = m_cfg.tol_atr * atr;
      int k = -1;
      for(int j = L.ib - 1; j >= 1; j--)
      {
         bool below_line  = TL_Cl(m_m15, j, s) < TL_LineAt(L, m_m15[j].time + m_sec15) - tol;
         bool below_swing = TL_Cl(m_m15, j, s) < L.pb - tol;
         if(below_line && below_swing) { k = j; break; }
      }
      if(k < 0 || k > m_cfg.break_max_bars) return false;

      datetime tb_close = m_m15[k].time + m_sec15;
      double z1 = TL_LineAt(L, tb_close);
      double zl = MathMin(z1, L.pb);
      double zh = MathMax(z1, L.pb);

      // M5 bars completed after the break (series 1..q)
      int  q = 0;
      bool bounded = false;
      for(int i = 1; i < m_n_5; i++)
      {
         if(m_m5[i].time < tb_close) { bounded = true; break; }
         q = i;
      }
      if(!bounded || q < 1) return false;              // history too short or break not yet followed by a closed M5 bar

      // Retest high, and the zone must not be reclaimed by any M5 close
      int    r  = 1;
      double hr = TL_Hi(m_m5, 1, s);
      for(int i = 1; i <= q; i++)
      {
         if(TL_Cl(m_m5, i, s) > zh + tol) return false;   // zone reclaimed => no trade
         double v = TL_Hi(m_m5, i, s);
         if(v > hr) { hr = v; r = i; }
      }
      if(hr < zl - m_cfg.zone_atr * atr) return false;     // retest never reached the zone

      double c1 = TL_Cl(m_m5, 1, s);
      if(MathAbs(c1 - zl) > m_cfg.max_entry_atr * atr) return false;

      // Trigger: close of bar 1 below the newest minor swing low older than the retest high
      int ml[];
      int nm = TL_CollectSwings(m_m5, m_n_5, m_cfg.minor_n, s, false, QC_TL_MAX_SWINGS, ml);
      int mi = -1;
      for(int n = 0; n < nm; n++)
         if(ml[n] > r) { mi = ml[n]; break; }
      if(mi < 0 || mi - r > m_cfg.pullback_bars || mi > q) return false;
      double mprice = TL_Lo(m_m5, mi, s);
      if(!(c1 < mprice)) return false;
      for(int j = 2; j < mi; j++)
         if(TL_Cl(m_m5, j, s) < mprice) return false;      // already broken earlier

      // Stop above the retest high, target at the nearest support below (view s)
      double sl_level = hr + m_cfg.sl_buf_atr * atr;
      double sl_dist  = sl_level - c1;
      double best = -DBL_MAX;
      for(int n = 0; n < nl; n++)
      {
         double v = TL_Lo(m_m15, lows[n], s);
         if(v < c1 && v > best) best = v;
      }
      double tgt_dist = (best > -DBL_MAX) ? c1 - best : 0.0;

      string why = StringFormat("MODE2_BREAK_RETEST %s|line A=%s@%.5f B=%s@%.5f|break_bar=%s|zone=[%.5f,%.5f]|retest_extreme=%.5f|minor_swing=%.5f@%s",
                                DirName((ENUM_SIGNAL_DIR)(-s)),
                                TimeToString(L.ta, TIME_DATE | TIME_MINUTES), (double)s * L.pa,
                                TimeToString(L.tb, TIME_DATE | TIME_MINUTES), (double)s * L.pb,
                                TimeToString(m_m15[k].time, TIME_DATE | TIME_MINUTES),
                                (double)s * ((s > 0) ? zl : zh), (double)s * ((s > 0) ? zh : zl),
                                (double)s * hr,
                                (double)s * mprice, TimeToString(m_m5[mi].time, TIME_DATE | TIME_MINUTES));
      return Finish(out, (ENUM_SIGNAL_DIR)(-s), sl_dist, tgt_dist, atr, why);
   }

public:
   CStrategyTrendlineMTF(const STrendlineCfg &cfg)
   {
      m_cfg = cfg;
      m_sym = "";
      m_n_h1 = 0;
      m_n_15 = 0;
      m_n_5 = 0;
      m_sec15 = 0;
      m_sec5 = 0;
      m_ready = false;
   }

   virtual ~CStrategyTrendlineMTF() { Deinit(); }

   //+---------------------------------------------------------------+
   //| Validate parameters. The EA timeframe must be M5.              |
   //| Params: sym, tf. Return: false on invalid params.              |
   //+---------------------------------------------------------------+
   virtual bool Init(const string sym, const ENUM_TIMEFRAMES tf)
   {
      if(tf != PERIOD_M5)
      {
         Print("QuantCore TrendlineMTF: EA timeframe must be M5 (trigger timeframe)");
         return false;
      }
      if(m_cfg.swing_n < 1 || m_cfg.minor_n < 1 || m_cfg.atr_period < 1 ||
         m_cfg.tol_atr < 0.0 || m_cfg.zone_atr <= 0.0 || m_cfg.max_entry_atr <= 0.0 ||
         m_cfg.confluence_relax < 1.0 || m_cfg.sl_buf_atr < 0.0 ||
         m_cfg.min_rr <= 0.0 || m_cfg.fallback_rr < m_cfg.min_rr ||
         m_cfg.pullback_bars < 3 || m_cfg.break_max_bars < 1 ||
         (int)m_cfg.mode < (int)TLM_BOUNCE || (int)m_cfg.mode > (int)TLM_BOTH)
      {
         Print("QuantCore TrendlineMTF: invalid parameters");
         return false;
      }
      m_sym   = sym;
      m_sec15 = PeriodSeconds(PERIOD_M15);
      m_sec5  = PeriodSeconds(PERIOD_M5);
      if(m_sec15 <= 0 || m_sec5 <= 0 || m_sec15 % m_sec5 != 0)
      {
         Print("QuantCore TrendlineMTF: PeriodSeconds failed");
         return false;
      }
      int ratio = m_sec15 / m_sec5;
      m_n_h1 = QC_TL_H1_BARS;
      m_n_15 = QC_TL_M15_BARS;
      // M5 history: pullback scan + minor swing reach, and the bars since the oldest allowed M15 break
      int need_pull  = 2 * m_cfg.pullback_bars + 2 * m_cfg.minor_n;
      int need_break = (m_cfg.break_max_bars + 1) * ratio + 2 * m_cfg.minor_n;
      m_n_5 = MathMax(need_pull, need_break) + QC_TL_M5_PAD;
      if(m_n_15 < m_cfg.atr_period + QC_TL_M5_PAD || m_n_h1 < 2 * m_cfg.swing_n + QC_TL_M5_PAD)
      {
         Print("QuantCore TrendlineMTF: history constants too small for parameters");
         return false;
      }
      ArraySetAsSeries(m_h1, true);
      ArraySetAsSeries(m_m15, true);
      ArraySetAsSeries(m_m5, true);
      m_ready = true;
      return true;
   }

   //+---------------------------------------------------------------+
   //| Nothing to release (no indicator handles). Return: none.       |
   //+---------------------------------------------------------------+
   virtual void Deinit() { m_ready = false; }

   //+---------------------------------------------------------------+
   //| M5 bars needed before signals are valid. Return: bars.         |
   //+---------------------------------------------------------------+
   virtual int WarmupBars() { return m_n_5; }

   //+---------------------------------------------------------------+
   //| Evaluate the last closed M5 bar (index 1) only.                |
   //| Params: out - signal; has_position, pos_dir - current state.   |
   //| Return: true if out holds an ENTRY. No EXIT signals: positions |
   //| are closed by SL/TP only.                                      |
   //+---------------------------------------------------------------+
   virtual bool OnNewBar(SSignal &out, const bool has_position, const ENUM_SIGNAL_DIR pos_dir)
   {
      ResetSignal(out);
      if(!m_ready || has_position) return false;
      if(!LoadRates()) return false;                   // fail closed on short/missing data

      double atr = 0.0;
      if(!TL_ATR(m_m15, m_n_15, m_cfg.atr_period, atr)) return false;

      bool do_bounce = (m_cfg.mode == TLM_BOUNCE || m_cfg.mode == TLM_BOTH);
      bool do_break  = (m_cfg.mode == TLM_BREAK_RETEST || m_cfg.mode == TLM_BOTH);

      if(do_bounce)
      {
         if(TryBounce(+1, atr, out)) return true;
         if(m_cfg.allow_short && TryBounce(-1, atr, out)) return true;
      }
      if(do_break)
      {
         if(TryBreakRetest(-1, atr, out)) return true;                       // down-line broken => LONG
         if(m_cfg.allow_short && TryBreakRetest(+1, atr, out)) return true; // up-line broken => SHORT
      }
      return false;
   }

   virtual string Name() { return "TrendlineMTF"; }

   //+---------------------------------------------------------------+
   //| Hash of all strategy parameters. Return: hex string.           |
   //+---------------------------------------------------------------+
   virtual string ParamHash()
   {
      return HashString(StringFormat("TLMTF|%d|%d|%d|%d|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%d|%d|%d",
                        (int)m_cfg.mode, m_cfg.swing_n, m_cfg.minor_n, m_cfg.atr_period,
                        m_cfg.tol_atr, m_cfg.zone_atr, m_cfg.max_entry_atr, m_cfg.confluence_relax,
                        m_cfg.sl_buf_atr, m_cfg.min_rr, m_cfg.fallback_rr,
                        m_cfg.pullback_bars, m_cfg.break_max_bars, (int)m_cfg.allow_short));
   }

   virtual int ParamSetCount() { return m_cfg.param_set_count; }
};

#endif // QC_STRATEGY_TRENDLINE_MTF_MQH
