//+------------------------------------------------------------------+
//|                                           10K3_Ultimate.mq5      |
//|               EMA Cross + RSI + ADX + ATR — ALL ISSUES FIXED     |
//+------------------------------------------------------------------+
#property copyright "10K3 Ultimate Fixed"
#property link      ""
#property version   "4.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>
#include <Trade\AccountInfo.mqh>

//+------------------------------------------------------------------+
//| ENUMS                                                            |
//+------------------------------------------------------------------+
enum ENUM_SPREAD_MODE
{
   SPREAD_MODE_FIXED   = 0,  // Fixed Points Max
   SPREAD_MODE_ATR_PCT = 1   // Percent of ATR
};

//+------------------------------------------------------------------+
//| INPUT PARAMETERS — FULLY UPDATED & OPTIMIZED                     |
//+------------------------------------------------------------------+
input group "===== SYMBOL & TIMEFRAME ====="
input string            InpSymbol               = "XAUUSD";       // Symbol
input ENUM_TIMEFRAMES   InpTF                   = PERIOD_H1;      // Timeframe

input group "===== LOT SIZE / RISK ====="
input bool              UsePercentRisk          = true;            // Use Percent Risk
input double            FixedLot                = 0.01;            // Fixed Lot (if not using % risk)
input double            RiskPercent             = 0.5;             // Risk Percent per trade
input double            MaxLotSize              = 1.0;             // Hard limit on lot size

input group "===== EMA SETTINGS ====="
input int               EMA_fast_period         = 9;               // EMA Fast Period
input int               EMA_slow_period         = 21;              // EMA Slow Period

input group "===== RSI SETTINGS ====="
input int               RSI_period              = 7;               // RSI Period
input double            RSI_overbought          = 70.0;            // RSI Overbought
input double            RSI_oversold            = 30.0;            // RSI Oversold

input group "===== ADX SETTINGS ====="
input int               ADX_period              = 14;              // ADX Period
input double            ADX_threshold           = 20.0;            // ADX Min Threshold

input group "===== ATR STOP LOSS / TAKE PROFIT ====="
input int               ATR_period              = 14;              // ATR Period
input double            SL_ATR_multiplier       = 1.2;             // SL = ATR x this
input double            TP_ATR_multiplier       = 2.4;             // TP = ATR x this (R:R = 1:2)

input group "===== SPREAD FILTER (FIXED!) ====="
input ENUM_SPREAD_MODE  SpreadFilterMode        = SPREAD_MODE_ATR_PCT; // Spread Filter Mode
input double            MaxSpreadPoints         = 100.0;           // Max Spread (fixed points mode)
input double            MaxSpreadATRPct         = 15.0;            // Max Spread as % of ATR

input group "===== TRADE LIMITS ====="
input int               MaxOpenTrades           = 2;               // Max total open trades
input int               MaxTradesPerBar         = 1;               // Max trades per bar
input int               SlippagePoints          = 50;              // Slippage in points

input group "===== TRAILING STOP ====="
input bool              UseTrailing             = true;            // Enable Trailing Stop
input double            TrailingATRMult         = 0.8;             // Trailing SL = ATR x this
input double            TrailingStartATRMult    = 1.5;             // Start trailing after ATR x this profit

input group "===== PARTIAL CLOSE ====="
input bool              PartialCloseEnable      = true;            // Enable Partial Close
input double            PartialClosePercent     = 0.5;             // Close this % of position
input double            PartialCloseTriggerATR  = 1.5;             // Trigger at ATR x this profit

input group "===== GLOBAL LIMITS ====="
input double            GlobalProfitTarget      = 0.0;             // Close all at $ profit (0=off)
input double            GlobalLossLimit         = 300.0;           // Close all at $ loss

input group "===== OTHER ====="
input bool              CloseOppositeOnSignal   = true;            // Close opposite trade on new signal
input bool              OnlyOnChartSymbol       = false;           // Only trade chart symbol
input int               MagicNumber             = 10003;           // Magic Number

//+------------------------------------------------------------------+
//| GLOBAL VARIABLES                                                 |
//+------------------------------------------------------------------+
CTrade         m_trade;
CPositionInfo  m_position;
CSymbolInfo    m_symbol;
CAccountInfo   m_account;

int            handleEMAfast;
int            handleEMAslow;
int            handleRSI;
int            handleADX;
int            handleATR;

double         bufEMAfast[];
double         bufEMAslow[];
double         bufRSI[];
double         bufADXmain[];
double         bufADXplus[];
double         bufADXminus[];
double         bufATR[];

datetime       lastBarTime;
int            tradesThisBar;
int            spreadRejectCount;

// Track partial close per ticket
struct PartialTrack
{
   ulong    ticket;
   bool     done;
};
PartialTrack   partialArr[];
int            partialCount;

//+------------------------------------------------------------------+
//| Detect proper filling mode for the broker                        |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING DetectFillingMode(string sym)
{
   long fillMode = 0;
   SymbolInfoInteger(sym, SYMBOL_FILLING_MODE, fillMode);

   if((fillMode & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      return ORDER_FILLING_FOK;

   if((fillMode & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      return ORDER_FILLING_IOC;

   return ORDER_FILLING_RETURN;
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   string sym = GetSymbol();

   if(!m_symbol.Name(sym))
   {
      Print("ERROR: Symbol ", sym, " not found!");
      return INIT_FAILED;
   }
   m_symbol.RefreshRates();

   // Setup trade object with auto-detected filling
   m_trade.SetExpertMagicNumber(MagicNumber);
   m_trade.SetDeviationInPoints(SlippagePoints);
   m_trade.SetTypeFilling(DetectFillingMode(sym));
   m_trade.SetMarginMode();

   // Create indicators
   handleEMAfast = iMA(sym, InpTF, EMA_fast_period, 0, MODE_EMA, PRICE_CLOSE);
   handleEMAslow = iMA(sym, InpTF, EMA_slow_period, 0, MODE_EMA, PRICE_CLOSE);
   handleRSI     = iRSI(sym, InpTF, RSI_period, PRICE_CLOSE);
   handleADX     = iADX(sym, InpTF, ADX_period);
   handleATR     = iATR(sym, InpTF, ATR_period);

   if(handleEMAfast == INVALID_HANDLE || handleEMAslow == INVALID_HANDLE ||
      handleRSI == INVALID_HANDLE || handleADX == INVALID_HANDLE ||
      handleATR == INVALID_HANDLE)
   {
      Print("ERROR: Failed to create indicator handles!");
      return INIT_FAILED;
   }

   ArraySetAsSeries(bufEMAfast, true);
   ArraySetAsSeries(bufEMAslow, true);
   ArraySetAsSeries(bufRSI, true);
   ArraySetAsSeries(bufADXmain, true);
   ArraySetAsSeries(bufADXplus, true);
   ArraySetAsSeries(bufADXminus, true);
   ArraySetAsSeries(bufATR, true);

   lastBarTime       = 0;
   tradesThisBar     = 0;
   spreadRejectCount = 0;
   partialCount      = 0;
   ArrayResize(partialArr, 0);

   Print("===========================================");
   Print("10K3 Ultimate v4.0 INITIALIZED");
   Print("Symbol: ", sym, " | TF: ", EnumToString(InpTF));
   Print("EMA: ", EMA_fast_period, "/", EMA_slow_period);
   Print("RSI: ", RSI_period, " [", RSI_oversold, "-", RSI_overbought, "]");
   Print("ADX: ", ADX_period, " threshold=", ADX_threshold);
   Print("ATR: SL=", SL_ATR_multiplier, "x  TP=", TP_ATR_multiplier,
         "x  R:R=1:", DoubleToString(TP_ATR_multiplier / SL_ATR_multiplier, 1));
   Print("Spread Mode: ", (SpreadFilterMode == SPREAD_MODE_ATR_PCT ?
         "ATR% (max " + DoubleToString(MaxSpreadATRPct, 1) + "%)" :
         "Fixed (max " + DoubleToString(MaxSpreadPoints, 0) + " pts)"));
   Print("Fill Mode: ", EnumToString(DetectFillingMode(sym)));
   Print("===========================================");

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                  |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(handleEMAfast != INVALID_HANDLE)  IndicatorRelease(handleEMAfast);
   if(handleEMAslow != INVALID_HANDLE)  IndicatorRelease(handleEMAslow);
   if(handleRSI != INVALID_HANDLE)      IndicatorRelease(handleRSI);
   if(handleADX != INVALID_HANDLE)      IndicatorRelease(handleADX);
   if(handleATR != INVALID_HANDLE)      IndicatorRelease(handleATR);

   if(spreadRejectCount > 0)
      Print("Total spread rejections during test: ", spreadRejectCount);
}

//+------------------------------------------------------------------+
//| Get the trading symbol                                           |
//+------------------------------------------------------------------+
string GetSymbol()
{
   return (OnlyOnChartSymbol) ? _Symbol : InpSymbol;
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   string sym = GetSymbol();
   if(!m_symbol.Name(sym))
      return;
   m_symbol.RefreshRates();

   //--- Check global profit/loss limits
   CheckGlobalProfitLoss(sym);

   //--- Copy ATR for trailing/partial (need current value)
   double atrCurrent[];
   ArraySetAsSeries(atrCurrent, true);
   if(CopyBuffer(handleATR, 0, 0, 2, atrCurrent) < 2)
      return;

   //--- Manage trailing stop on existing positions
   if(UseTrailing)
      ManageTrailingStop(sym, atrCurrent[0]);

   //--- Manage partial close
   if(PartialCloseEnable)
      ManagePartialClose(sym, atrCurrent[0]);

   //--- Only process signals on new bar
   datetime currentBarTime = iTime(sym, InpTF, 0);
   if(currentBarTime == 0)
      return;
   if(currentBarTime == lastBarTime)
      return;

   lastBarTime   = currentBarTime;
   tradesThisBar = 0;

   //--- Copy indicator buffers (bars 0, 1, 2)
   if(CopyBuffer(handleEMAfast, 0, 0, 3, bufEMAfast) < 3) return;
   if(CopyBuffer(handleEMAslow, 0, 0, 3, bufEMAslow) < 3) return;
   if(CopyBuffer(handleRSI, 0, 0, 3, bufRSI) < 3)         return;
   if(CopyBuffer(handleADX, 0, 0, 3, bufADXmain) < 3)     return;
   if(CopyBuffer(handleADX, 1, 0, 3, bufADXplus) < 3)     return;
   if(CopyBuffer(handleADX, 2, 0, 3, bufADXminus) < 3)    return;
   if(CopyBuffer(handleATR, 0, 0, 3, bufATR) < 3)         return;

   //--- Use bar[1] (last completed bar) for all signals
   double emaFast1  = bufEMAfast[1];
   double emaSlow1  = bufEMAslow[1];
   double emaFast2  = bufEMAfast[2];
   double emaSlow2  = bufEMAslow[2];
   double rsi1      = bufRSI[1];
   double adxMain1  = bufADXmain[1];
   double adxPlus1  = bufADXplus[1];
   double adxMinus1 = bufADXminus[1];
   double atr1      = bufATR[1];

   if(atr1 <= 0)
      return;

   //--- SIGNAL DETECTION ---

   // EMA Crossover
   bool emaBullishCross = (emaFast2 <= emaSlow2) && (emaFast1 > emaSlow1);
   bool emaBearishCross = (emaFast2 >= emaSlow2) && (emaFast1 < emaSlow1);

   // RSI Filter — not in extreme zones
   bool rsiBuyOK  = (rsi1 > RSI_oversold && rsi1 < RSI_overbought);
   bool rsiSellOK = (rsi1 > RSI_oversold && rsi1 < RSI_overbought);

   // RSI Momentum confirmation
   bool rsiBuyMomentum  = (rsi1 > 45.0);
   bool rsiSellMomentum = (rsi1 < 55.0);

   // ADX Trend strength + direction
   bool adxTrending = (adxMain1 >= ADX_threshold);
   bool adxBullish  = (adxPlus1 > adxMinus1);
   bool adxBearish  = (adxMinus1 > adxPlus1);

   //--- BUY SIGNAL
   bool buySignal  = emaBullishCross && rsiBuyOK && rsiBuyMomentum &&
                     adxTrending && adxBullish;

   //--- SELL SIGNAL
   bool sellSignal = emaBearishCross && rsiSellOK && rsiSellMomentum &&
                     adxTrending && adxBearish;

   //--- Execute trades
   if(buySignal)
   {
      if(CloseOppositeOnSignal)
         ClosePositionsInDirection(sym, POSITION_TYPE_SELL);
      ExecuteTrade(ORDER_TYPE_BUY, atr1, sym);
   }

   if(sellSignal)
   {
      if(CloseOppositeOnSignal)
         ClosePositionsInDirection(sym, POSITION_TYPE_BUY);
      ExecuteTrade(ORDER_TYPE_SELL, atr1, sym);
   }
}

//+------------------------------------------------------------------+
//| Check if spread is acceptable                                    |
//+------------------------------------------------------------------+
bool IsSpreadOK(string sym, double atrValue)
{
   m_symbol.RefreshRates();
   double spreadPts = (double)m_symbol.Spread();
   double spreadPrice = spreadPts * m_symbol.Point();

   if(SpreadFilterMode == SPREAD_MODE_ATR_PCT)
   {
      // Spread must be less than X% of ATR
      if(atrValue <= 0)
         return true;

      double spreadPct = (spreadPrice / atrValue) * 100.0;

      if(spreadPct > MaxSpreadATRPct)
      {
         spreadRejectCount++;
         if(spreadRejectCount <= 20 || spreadRejectCount % 100 == 0)
            Print("Spread too high: ", DoubleToString(spreadPct, 1),
                  "% of ATR (max ", DoubleToString(MaxSpreadATRPct, 1),
                  "%) | Spread=", DoubleToString(spreadPts, 0),
                  " ATR=", DoubleToString(atrValue, 2));
         return false;
      }
   }
   else
   {
      if(spreadPts > MaxSpreadPoints)
      {
         spreadRejectCount++;
         if(spreadRejectCount <= 20 || spreadRejectCount % 100 == 0)
            Print("Spread too high: ", DoubleToString(spreadPts, 0),
                  " > ", DoubleToString(MaxSpreadPoints, 0),
                  " [rejection #", spreadRejectCount, "]");
         return false;
      }
   }

   return true;
}

//+------------------------------------------------------------------+
//| Execute a trade with all safety checks                           |
//+------------------------------------------------------------------+
bool ExecuteTrade(ENUM_ORDER_TYPE orderType, double atrValue, string sym)
{
   //--- SAFETY CHECKS ---

   // Max open trades
   if(CountPositions(sym) >= MaxOpenTrades)
      return false;

   // Max trades this bar
   if(tradesThisBar >= MaxTradesPerBar)
      return false;

   // Same direction already open
   if(HasPositionInDirection(sym, orderType))
      return false;

   // Spread check (smart)
   if(!IsSpreadOK(sym, atrValue))
      return false;

   //--- CALCULATE SL / TP ---
   m_symbol.RefreshRates();
   int digits = m_symbol.Digits();

   double slDistance = atrValue * SL_ATR_multiplier;
   double tpDistance = atrValue * TP_ATR_multiplier;

   // Ensure minimum SL/TP distance
   double minStopLevel = m_symbol.StopsLevel() * m_symbol.Point();
   if(slDistance < minStopLevel)
      slDistance = minStopLevel * 1.5;
   if(tpDistance < minStopLevel)
      tpDistance = minStopLevel * 1.5;

   double price, sl, tp;

   if(orderType == ORDER_TYPE_BUY)
   {
      price = m_symbol.Ask();
      sl    = NormalizeDouble(price - slDistance, digits);
      tp    = NormalizeDouble(price + tpDistance, digits);
   }
   else
   {
      price = m_symbol.Bid();
      sl    = NormalizeDouble(price + slDistance, digits);
      tp    = NormalizeDouble(price - tpDistance, digits);
   }

   //--- CALCULATE LOT SIZE ---
   double lots = CalculateLotSize(slDistance, sym);
   if(lots <= 0)
   {
      Print("Invalid lot size");
      return false;
   }

   //--- SEND ORDER ---
   string dir = (orderType == ORDER_TYPE_BUY) ? "BUY" : "SELL";
   string comment = StringFormat("10K3|%s|ATR=%.1f", dir, atrValue);

   bool result = false;
   if(orderType == ORDER_TYPE_BUY)
      result = m_trade.Buy(lots, sym, price, sl, tp, comment);
   else
      result = m_trade.Sell(lots, sym, price, sl, tp, comment);

   if(result)
   {
      uint retcode = m_trade.ResultRetcode();
      if(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_PLACED ||
         retcode == TRADE_RETCODE_DONE_PARTIAL)
      {
         tradesThisBar++;
         Print("OPEN ", dir, ": Lots=", DoubleToString(lots, 2),
               " Price=", DoubleToString(price, digits),
               " SL=", DoubleToString(sl, digits),
               " TP=", DoubleToString(tp, digits),
               " ATR=", DoubleToString(atrValue, 2),
               " Spread=", m_symbol.Spread());
         return true;
      }
      else
      {
         Print("Order placed but retcode: ", retcode, " - ", m_trade.ResultRetcodeDescription());
         return false;
      }
   }
   else
   {
      Print("Order FAILED: ", m_trade.ResultRetcode(), " - ", m_trade.ResultRetcodeDescription());

      // If filling mode was wrong, try to fix it
      if(m_trade.ResultRetcode() == TRADE_RETCODE_INVALID_FILL)
      {
         Print("Attempting to fix fill mode...");
         FixFillingMode(sym);

         // Retry once
         if(orderType == ORDER_TYPE_BUY)
            result = m_trade.Buy(lots, sym, price, sl, tp, comment);
         else
            result = m_trade.Sell(lots, sym, price, sl, tp, comment);

         if(result && (m_trade.ResultRetcode() == TRADE_RETCODE_DONE))
         {
            tradesThisBar++;
            Print("RETRY SUCCESS: ", dir, " Lots=", DoubleToString(lots, 2));
            return true;
         }
      }
      return false;
   }
}

//+------------------------------------------------------------------+
//| Fix filling mode by trying all options                           |
//+------------------------------------------------------------------+
void FixFillingMode(string sym)
{
   long fillMode = 0;
   SymbolInfoInteger(sym, SYMBOL_FILLING_MODE, fillMode);

   if((fillMode & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
   {
      m_trade.SetTypeFilling(ORDER_FILLING_IOC);
      Print("Switched to IOC filling");
   }
   else if((fillMode & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
   {
      m_trade.SetTypeFilling(ORDER_FILLING_FOK);
      Print("Switched to FOK filling");
   }
   else
   {
      m_trade.SetTypeFilling(ORDER_FILLING_RETURN);
      Print("Switched to RETURN filling");
   }
}

//+------------------------------------------------------------------+
//| Calculate lot size based on risk                                 |
//+------------------------------------------------------------------+
double CalculateLotSize(double slDistance, string sym)
{
   double lots = FixedLot;

   if(UsePercentRisk && slDistance > 0)
   {
      double balance    = m_account.Balance();
      double riskAmount = balance * (RiskPercent / 100.0);
      double tickValue  = m_symbol.TickValue();
      double tickSize   = m_symbol.TickSize();

      if(tickSize <= 0 || tickValue <= 0)
      {
         Print("Warning: tickSize=", tickSize, " tickValue=", tickValue, " using fixed lot");
         return FixedLot;
      }

      double slTicks = slDistance / tickSize;
      if(slTicks <= 0)
         return FixedLot;

      lots = riskAmount / (slTicks * tickValue);
   }

   // Apply broker limits
   double minLot  = m_symbol.LotsMin();
   double maxLot  = m_symbol.LotsMax();
   double lotStep = m_symbol.LotsStep();

   if(minLot <= 0) minLot = 0.01;
   if(lotStep <= 0) lotStep = 0.01;

   lots = MathMax(lots, minLot);
   lots = MathMin(lots, MaxLotSize);
   lots = MathMin(lots, maxLot);

   // Round down to lot step
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = NormalizeDouble(lots, 2);

   if(lots < minLot)
      lots = minLot;

   return lots;
}

//+------------------------------------------------------------------+
//| Manage Trailing Stop (ATR-based, not point-based)                |
//+------------------------------------------------------------------+
void ManageTrailingStop(string sym, double atrNow)
{
   if(atrNow <= 0) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;

      double openPrice = m_position.PriceOpen();
      double currentSL = m_position.StopLoss();
      double currentTP = m_position.TakeProfit();
      int    digits    = m_symbol.Digits();

      double trailDistance = atrNow * TrailingATRMult;
      double triggerDist   = atrNow * TrailingStartATRMult;

      m_symbol.RefreshRates();

      if(m_position.PositionType() == POSITION_TYPE_BUY)
      {
         double bid = m_symbol.Bid();
         double profit = bid - openPrice;

         if(profit >= triggerDist)
         {
            double newSL = NormalizeDouble(bid - trailDistance, digits);

            // Only move SL up
            if(newSL > currentSL + m_symbol.Point() && newSL < bid)
            {
               if(m_trade.PositionModify(m_position.Ticket(), newSL, currentTP))
                  Print("TRAIL BUY: SL ", DoubleToString(currentSL, digits),
                        " -> ", DoubleToString(newSL, digits),
                        " (profit=", DoubleToString(profit, digits), ")");
            }
         }
      }
      else if(m_position.PositionType() == POSITION_TYPE_SELL)
      {
         double ask = m_symbol.Ask();
         double profit = openPrice - ask;

         if(profit >= triggerDist)
         {
            double newSL = NormalizeDouble(ask + trailDistance, digits);

            // Only move SL down (for sells)
            if((currentSL == 0 || newSL < currentSL - m_symbol.Point()) && newSL > ask)
            {
               if(m_trade.PositionModify(m_position.Ticket(), newSL, currentTP))
                  Print("TRAIL SELL: SL ", DoubleToString(currentSL, digits),
                        " -> ", DoubleToString(newSL, digits),
                        " (profit=", DoubleToString(profit, digits), ")");
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Check if ticket has been partially closed already                |
//+------------------------------------------------------------------+
bool IsPartialDone(ulong ticket)
{
   for(int i = 0; i < partialCount; i++)
   {
      if(partialArr[i].ticket == ticket)
         return partialArr[i].done;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Mark ticket as partially closed                                  |
//+------------------------------------------------------------------+
void MarkPartialDone(ulong ticket)
{
   // Check if already exists
   for(int i = 0; i < partialCount; i++)
   {
      if(partialArr[i].ticket == ticket)
      {
         partialArr[i].done = true;
         return;
      }
   }
   // Add new
   partialCount++;
   ArrayResize(partialArr, partialCount);
   partialArr[partialCount - 1].ticket = ticket;
   partialArr[partialCount - 1].done   = true;
}

//+------------------------------------------------------------------+
//| Clean up partial close tracking for closed positions             |
//+------------------------------------------------------------------+
void CleanPartialTracking()
{
   if(partialCount == 0) return;

   PartialTrack temp[];
   int newCount = 0;

   for(int i = 0; i < partialCount; i++)
   {
      // Check if position still exists
      bool exists = false;
      for(int j = PositionsTotal() - 1; j >= 0; j--)
      {
         if(m_position.SelectByIndex(j))
         {
            if(m_position.Ticket() == partialArr[i].ticket)
            {
               exists = true;
               break;
            }
         }
      }
      if(exists)
      {
         newCount++;
         ArrayResize(temp, newCount);
         temp[newCount - 1] = partialArr[i];
      }
   }

   ArrayResize(partialArr, newCount);
   for(int i = 0; i < newCount; i++)
      partialArr[i] = temp[i];
   partialCount = newCount;
}

//+------------------------------------------------------------------+
//| Manage Partial Close (ATR-based trigger)                         |
//+------------------------------------------------------------------+
void ManagePartialClose(string sym, double atrNow)
{
   if(atrNow <= 0) return;

   // Periodically clean tracking
   static int cleanCounter = 0;
   cleanCounter++;
   if(cleanCounter >= 1000)
   {
      CleanPartialTracking();
      cleanCounter = 0;
   }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;

      ulong  ticket   = m_position.Ticket();
      double openPrice = m_position.PriceOpen();
      double volume   = m_position.Volume();

      // Already done?
      if(IsPartialDone(ticket))
         continue;

      double minLot = m_symbol.LotsMin();
      if(volume <= minLot)
         continue;

      m_symbol.RefreshRates();

      double triggerDist = atrNow * PartialCloseTriggerATR;
      double profit = 0;

      if(m_position.PositionType() == POSITION_TYPE_BUY)
         profit = m_symbol.Bid() - openPrice;
      else
         profit = openPrice - m_symbol.Ask();

      if(profit >= triggerDist)
      {
         double closeLots = NormalizeDouble(volume * PartialClosePercent, 2);
         double lotStep   = m_symbol.LotsStep();
         if(lotStep <= 0) lotStep = 0.01;

         closeLots = MathFloor(closeLots / lotStep) * lotStep;
         closeLots = MathMax(closeLots, minLot);

         double remaining = volume - closeLots;
         if(remaining < minLot)
            closeLots = volume - minLot;

         if(closeLots >= minLot && closeLots < volume)
         {
            if(m_trade.PositionClosePartial(ticket, closeLots))
            {
               MarkPartialDone(ticket);
               Print("PARTIAL CLOSE: ", DoubleToString(closeLots, 2),
                     " of ", DoubleToString(volume, 2),
                     " lots | Profit dist=", DoubleToString(profit, 2));
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Check global profit/loss and close all if triggered              |
//+------------------------------------------------------------------+
void CheckGlobalProfitLoss(string sym)
{
   double totalProfit = 0;
   int    posCount = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;

      totalProfit += m_position.Profit() + m_position.Swap() + m_position.Commission();
      posCount++;
   }

   if(posCount == 0) return;

   if(GlobalProfitTarget > 0 && totalProfit >= GlobalProfitTarget)
   {
      Print("GLOBAL PROFIT TARGET HIT: $", DoubleToString(totalProfit, 2), " — Closing all");
      CloseAllPositions(sym);
      return;
   }

   if(GlobalLossLimit > 0 && totalProfit <= -GlobalLossLimit)
   {
      Print("GLOBAL LOSS LIMIT HIT: $", DoubleToString(totalProfit, 2), " — Closing all");
      CloseAllPositions(sym);
      return;
   }
}

//+------------------------------------------------------------------+
//| Close all EA positions                                           |
//+------------------------------------------------------------------+
void CloseAllPositions(string sym)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;

      if(!m_trade.PositionClose(m_position.Ticket()))
         Print("Failed to close ticket ", m_position.Ticket(), ": ", m_trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| Close positions in a specific direction                          |
//+------------------------------------------------------------------+
void ClosePositionsInDirection(string sym, ENUM_POSITION_TYPE posType)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;

      if(m_position.PositionType() == posType)
      {
         if(m_trade.PositionClose(m_position.Ticket()))
            Print("CLOSED opposite ", EnumToString(posType), " ticket ", m_position.Ticket());
      }
   }
}

//+------------------------------------------------------------------+
//| Count open positions for this EA                                 |
//+------------------------------------------------------------------+
int CountPositions(string sym)
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;
      count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| Check if position exists in same direction                       |
//+------------------------------------------------------------------+
bool HasPositionInDirection(string sym, ENUM_ORDER_TYPE orderType)
{
   ENUM_POSITION_TYPE posType = (orderType == ORDER_TYPE_BUY) ?
                                 POSITION_TYPE_BUY : POSITION_TYPE_SELL;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!m_position.SelectByIndex(i)) continue;
      if(m_position.Magic() != MagicNumber) continue;
      if(m_position.Symbol() != sym) continue;
      if(m_position.PositionType() == posType)
         return true;
   }
   return false;
}
//+------------------------------------------------------------------+