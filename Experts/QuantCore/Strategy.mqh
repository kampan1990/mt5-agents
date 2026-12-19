//+------------------------------------------------------------------+
//| Strategy.mqh                                                      |
//| QuantCore EA - strategy interface and factory                     |
//| Version: 1.0.0                                                    |
//| Created: 2026-12-19                                               |
//|                                                                   |
//| Rules for every strategy:                                         |
//|  1. Read closed bars only (index >= 1), never bar 0.              |
//|  2. Every ENTRY returns sl_distance > 0 and tp_distance > 0.      |
//|  3. Hysteresis: exit threshold differs from entry threshold.      |
//|  4. No hidden state outside the class (reproducible in tester).   |
//|  5. A strategy never sends orders, it only returns an SSignal.    |
//+------------------------------------------------------------------+
#ifndef QC_STRATEGY_MQH
#define QC_STRATEGY_MQH

#include "Types.mqh"
#include "Utils.mqh"

//+------------------------------------------------------------------+
//| IStrategy: pluggable strategy interface                           |
//+------------------------------------------------------------------+
class IStrategy
{
public:
   virtual            ~IStrategy() {}
   // Create indicator handles and validate parameters. false => EA does not start.
   virtual bool       Init(const string sym, const ENUM_TIMEFRAMES tf) = 0;
   // Release indicator handles.
   virtual void       Deinit() = 0;
   // Closed bars required before the first signal.
   virtual int        WarmupBars() = 0;
   // Called once per new bar. true = a signal is in out.
   virtual bool       OnNewBar(SSignal &out, const bool has_position,
                               const ENUM_SIGNAL_DIR pos_dir) = 0;
   virtual string     Name() = 0;
   // Hash of the parameter set (logged with every event).
   virtual string     ParamHash() = 0;
   // Number of parameter sets that were optimized (for Deflated Sharpe).
   virtual int        ParamSetCount() = 0;
};

// Concrete strategies come after the interface so they can derive from it.
#include "strategies/StrategyDonchianTrend.mqh"
#include "strategies/StrategyTrendlineMTF.mqh"

//+------------------------------------------------------------------+
//| Strategy factory.                                                 |
//| Params: id - strategy id; cfg - Donchian parameters;              |
//|         tcfg - Trendline MTF parameters.                          |
//| Return: new strategy (caller deletes it) or NULL => EA must stop. |
//+------------------------------------------------------------------+
IStrategy* CreateStrategy(const ENUM_STRATEGY_ID id, const SStrategyCfg &cfg, const STrendlineCfg &tcfg)
{
   switch(id)
   {
      case STRAT_DONCHIAN:
         return new CStrategyDonchianTrend(cfg);
      case STRAT_TRENDLINE_MTF:
         return new CStrategyTrendlineMTF(tcfg);
   }
   return NULL;
}

#endif // QC_STRATEGY_MQH
