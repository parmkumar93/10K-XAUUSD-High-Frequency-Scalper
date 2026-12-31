//+------------------------------------------------------------------+
//| XAUUSD_HF_Scalper_fixed.mq5                                      |
//| Corrected compile-ready HF scalper for XAUUSD (M1 default)       |
//+------------------------------------------------------------------+
#property copyright "Fixed"
#property version   "1.04"
#property strict

#include <Trade/Trade.mqh>
CTrade trade;

//---------------- Inputs ------------------------------------------------
input string          InpSymbol            = "XAUUSD";
input ENUM_TIMEFRAMES InpTF                = PERIOD_M1;
input bool            UsePercentRisk       = false;
input double          FixedLot             = 0.10;
input double          RiskPercent          = 0.5;
input int             EMA_fast_period      = 5;
input int             EMA_slow_period      = 13;
input int             RSI_period           = 7;
input double          RSI_overbought       = 76.0;
input double          RSI_oversold         = 24.0;
input int             ADX_period           = 14;
input double          ADX_threshold        = 12.0;
input int             ATR_period           = 14;
input double          ATR_SL_mult          = 0.45;
input double          ATR_TP_mult          = 0.35;
input int             MaxTradesPerBar      = 1;
input int             MaxTradesPerMinute   = 3;
input int             CooldownMs           = 500;
input int             SlippagePoints       = 12;
input double          MaxSpreadPoints      = 25;
input bool            UseTrailing          = true;
input double          TrailingStartPct     = 0.6;
input double          TrailStepPoints      = 5;
input bool            PartialCloseEnable   = false;
input double          PartialClosePercent  = 0.5;
input bool            OnlyOnChartSymbol    = false;

// NEW: profit target (total profit across EA positions)
input double          ProfitTarget         = 10000.0;   // close EA positions when total profit >= this
//------------------------------------------------------------------------

//--- indicator handles
int handle_ema_fast = INVALID_HANDLE;
int handle_ema_slow = INVALID_HANDLE;
int handle_rsi      = INVALID_HANDLE;
int handle_adx      = INVALID_HANDLE;
int handle_atr      = INVALID_HANDLE;

//--- state
datetime last_bar_time      = 0;
int      trades_this_bar    = 0;
datetime last_minute        = 0;
int      trades_this_minute = 0;
datetime last_trade_time    = 0;
const int EA_MAGIC = 777001;

//+------------------------------------------------------------------+
//| OnInit                                                           |
//+------------------------------------------------------------------+
int OnInit()
  {
   // Ensure symbol exists in Market Watch
   if(!SymbolSelect(InpSymbol, true))
      PrintFormat("Warning: symbol %s not selectable - ensure it exists in Market Watch", InpSymbol);

   // Create indicator handles (MQL5 correct signature)
   handle_ema_fast = iMA(InpSymbol, InpTF, EMA_fast_period, 0, MODE_EMA, PRICE_CLOSE);
   handle_ema_slow = iMA(InpSymbol, InpTF, EMA_slow_period, 0, MODE_EMA, PRICE_CLOSE);
   handle_rsi      = iRSI(InpSymbol, InpTF, RSI_period, PRICE_CLOSE);
   handle_adx      = iADX(InpSymbol, InpTF, ADX_period);
   handle_atr      = iATR(InpSymbol, InpTF, ATR_period);

   // Report if any handle not created
   if(handle_ema_fast==INVALID_HANDLE) Print("ERROR: EMA fast handle creation failed");
   if(handle_ema_slow==INVALID_HANDLE) Print("ERROR: EMA slow handle creation failed");
   if(handle_rsi==INVALID_HANDLE)      Print("ERROR: RSI handle creation failed");
   if(handle_adx==INVALID_HANDLE)      Print("ERROR: ADX handle creation failed");
   if(handle_atr==INVALID_HANDLE)      Print("ERROR: ATR handle creation failed");

   last_bar_time = 0;
   trades_this_bar = 0;
   trades_this_minute = 0;
   last_minute = TimeCurrent();

   Print("XAUUSD_HF_Scalper_fixed initialized (v1.04)");
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| OnDeinit                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(handle_ema_fast!=INVALID_HANDLE) IndicatorRelease(handle_ema_fast);
   if(handle_ema_slow!=INVALID_HANDLE) IndicatorRelease(handle_ema_slow);
   if(handle_rsi!=INVALID_HANDLE)      IndicatorRelease(handle_rsi);
   if(handle_adx!=INVALID_HANDLE)      IndicatorRelease(handle_adx);
   if(handle_atr!=INVALID_HANDLE)      IndicatorRelease(handle_atr);
  }

//+------------------------------------------------------------------+
//| Utility: copy latest value from indicator handle                 |
//+------------------------------------------------------------------+
bool GetLatestValue(int handle, double &value)
  {
   if(handle==INVALID_HANDLE) return(false);
   double buf[];
   if(CopyBuffer(handle, 0, 0, 1, buf) <= 0) return(false);
   value = buf[0];
   return(true);
  }

//+------------------------------------------------------------------+
//| Compute lot size (fixed or percent-based)                        |
//+------------------------------------------------------------------+
double ComputeLot(double sl_price)
  {
   // Use fixed lot quickly if percent risk disabled
   if(!UsePercentRisk)
      return(NormalizeDouble(FixedLot,2));

   // Gather instrument and account parameters
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double risk_amount = balance * (RiskPercent / 100.0);

   // Use robust symbol info names for MQL5
   double tick_value = SymbolInfoDouble(InpSymbol, SYMBOL_TRADE_TICK_VALUE);
   double point      = SymbolInfoDouble(InpSymbol, SYMBOL_POINT);
   double price      = SymbolInfoDouble(InpSymbol, SYMBOL_BID);

   if(tick_value <= 0 || point <= 0 || price <= 0) return(NormalizeDouble(FixedLot,2));

   double sl_points = MathAbs(price - sl_price) / point;
   if(sl_points <= 0) return(NormalizeDouble(FixedLot,2));

   double lot = risk_amount / (sl_points * tick_value);

   // Respect broker limits
   double minlot = SymbolInfoDouble(InpSymbol, SYMBOL_VOLUME_MIN);
   double lot_step = SymbolInfoDouble(InpSymbol, SYMBOL_VOLUME_STEP);
   if(minlot <= 0) minlot = 0.01;
   if(lot < minlot) lot = minlot;
   if(lot_step <= 0) lot_step = 0.01;

   // Normalize to step
   lot = MathFloor(lot / lot_step) * lot_step;
   // Limit decimal places reasonably
   int digits = 2;
   return(NormalizeDouble(lot, digits));
  }

//+------------------------------------------------------------------+
//| Close EA positions when combined profit reaches target           |
//+------------------------------------------------------------------+
void CheckAndCloseOnProfit(double targetProfit)
  {
   if(targetProfit <= 0) return;

   double totalProfit = 0.0;
   int cnt = PositionsTotal();
   // Sum profit of positions that have our EA magic
   for(int i = cnt - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      long pos_magic = PositionGetInteger(POSITION_MAGIC);
      if(pos_magic != EA_MAGIC) continue; // only EA positions
      totalProfit += PositionGetDouble(POSITION_PROFIT);
     }

   // If profit target reached, close all EA positions
   if(totalProfit >= targetProfit)
     {
      PrintFormat("Profit target reached (%.2f >= %.2f). Closing EA positions...", totalProfit, targetProfit);
      CTrade tr;
      int total2 = PositionsTotal();
      for(int j = total2 - 1; j >= 0; j--)
        {
         ulong ticket2 = PositionGetTicket(j);
         if(ticket2 == 0) continue;
         if(!PositionSelectByTicket(ticket2)) continue;
         long pos_magic2 = PositionGetInteger(POSITION_MAGIC);
         if(pos_magic2 != EA_MAGIC) continue; // only EA positions
         // Close by ticket
         bool closed = tr.PositionClose(ticket2);
         if(!closed)
            PrintFormat("Failed to close position ticket %I64u (code=%d): %s", ticket2, tr.ResultRetcode(), tr.ResultRetcodeDescription());
        }
     }
  }

//+------------------------------------------------------------------+
//| OnTick                                                            |
//+------------------------------------------------------------------+
void OnTick()
  {
   // First: check profit target and close EA positions if reached
   CheckAndCloseOnProfit(ProfitTarget);

   if(OnlyOnChartSymbol && _Symbol != InpSymbol) return;

   // ensure symbol has quotes
   if(!SymbolInfoInteger(InpSymbol, SYMBOL_SELECT)) return;

   double ask = SymbolInfoDouble(InpSymbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(InpSymbol, SYMBOL_BID);
   double point = SymbolInfoDouble(InpSymbol, SYMBOL_POINT);
   if(point <= 0 || ask <= 0 || bid <= 0) return;

   double spread_points = (ask - bid) / point;
   if(spread_points > MaxSpreadPoints) return;

   // per-bar and per-minute rate limits
   datetime now = TimeCurrent();
   MqlRates rates[2];
   if(CopyRates(InpSymbol, InpTF, 0, 2, rates) <= 0) return;

   if(rates[0].time != last_bar_time)
     {
      last_bar_time = rates[0].time;
      trades_this_bar = 0;
     }

   datetime current_minute = now - (now % 60);
   if(current_minute != last_minute)
     {
      last_minute = current_minute;
      trades_this_minute = 0;
     }

   if(trades_this_bar >= MaxTradesPerBar) return;
   if(trades_this_minute >= MaxTradesPerMinute) return;

   static datetime last_attempt = 0;
   if((now - last_attempt) * 1000 < CooldownMs) return;
   last_attempt = now;

   // read indicators (safely)
   double ema_f=0.0, ema_s=0.0, rsi=0.0, adx=0.0, atr=0.0;
   if(!GetLatestValue(handle_ema_fast, ema_f)) return;
   if(!GetLatestValue(handle_ema_slow, ema_s)) return;
   if(!GetLatestValue(handle_rsi, rsi)) return;
   if(!GetLatestValue(handle_adx, adx)) return;
   if(!GetLatestValue(handle_atr, atr)) return;
   if(atr <= 0.0) return;

   bool long_signal  = (ema_f > ema_s) && (rsi < RSI_overbought) && (adx >= ADX_threshold);
   bool short_signal = (ema_f < ema_s) && (rsi > RSI_oversold) && (adx >= ADX_threshold);

   if(long_signal || short_signal)
     {
      double entry_price, sl_price, tp_price;
      if(long_signal)
        {
         entry_price = ask;
         sl_price = entry_price - atr * ATR_SL_mult;
         tp_price = entry_price + atr * ATR_TP_mult;
        }
      else
        {
         entry_price = bid;
         sl_price = entry_price + atr * ATR_SL_mult;
         tp_price = entry_price - atr * ATR_TP_mult;
        }

      double lot = ComputeLot(sl_price);
      if(lot <= 0.0) return;

      // Execute trade with explicit magic
      trade.SetExpertMagicNumber(EA_MAGIC);
      trade.SetDeviationInPoints(SlippagePoints);

      bool executed = false;
      if(long_signal)
         executed = trade.Buy(lot, InpSymbol, entry_price, sl_price, tp_price, "HFScalpBuy");
      else
         executed = trade.Sell(lot, InpSymbol, entry_price, sl_price, tp_price, "HFScalpSell");

      if(executed)
        {
         trades_this_bar++;
         trades_this_minute++;
         last_trade_time = now;
         PrintFormat("Trade executed: %s lot=%.2f SL=%.5f TP=%.5f", (long_signal?"BUY":"SELL"), lot, sl_price, tp_price);
        }
      else
        {
         PrintFormat("Trade failed: %s (code=%d)", trade.ResultRetcodeDescription(), trade.ResultRetcode());
        }
     }

   if(UseTrailing)
      ManageTrailingAndPartial();
  }

//+------------------------------------------------------------------+
//| Manage trailing and optional partial close                       |
//+------------------------------------------------------------------+
void ManageTrailingAndPartial()
  {
   double point = SymbolInfoDouble(InpSymbol, SYMBOL_POINT);
   if(point <= 0) return;

   for(int i=0;i<PositionsTotal();i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      string pos_sym = PositionGetString(POSITION_SYMBOL);
      if(pos_sym != InpSymbol) continue;

      long pos_magic = PositionGetInteger(POSITION_MAGIC);
      if(pos_magic != EA_MAGIC) continue;

      int type = (int)PositionGetInteger(POSITION_TYPE);
      double volume = PositionGetDouble(POSITION_VOLUME);
      double price_open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      double tp = PositionGetDouble(POSITION_TP);

      double current_price = (type == POSITION_TYPE_BUY) ? SymbolInfoDouble(InpSymbol, SYMBOL_BID) : SymbolInfoDouble(InpSymbol, SYMBOL_ASK);
      if(current_price <= 0) continue;

      double achieved = 0.0;
      if(type == POSITION_TYPE_BUY && tp > price_open)
         achieved = (current_price - price_open) / (tp - price_open);
      else if(type == POSITION_TYPE_SELL && tp < price_open)
         achieved = (price_open - current_price) / (price_open - tp);

      if(achieved >= TrailingStartPct && tp != 0)
        {
         double desired_sl = sl;
         double min_step = TrailStepPoints * point;
         if(type == POSITION_TYPE_BUY)
           {
            double candidate = current_price - ((tp - price_open) * TrailingStartPct);
            if(candidate > sl + min_step) desired_sl = candidate;
           }
         else
           {
            double candidate = current_price + ((price_open - tp) * TrailingStartPct);
            if(candidate < sl - min_step) desired_sl = candidate;
           }

         if(desired_sl != sl)
           {
            trade.PositionModify(ticket, desired_sl, tp);
           }
        }

      // Partial close is intentionally left minimal to avoid heavy API calls in HFT mode
      if(PartialCloseEnable && volume > SymbolInfoDouble(InpSymbol, SYMBOL_VOLUME_MIN))
        {
         // Example partial close:
         // double to_close = volume * PartialClosePercent;
         // trade.PositionClosePartial(ticket, to_close);
        }
     }
  }
//+------------------------------------------------------------------+