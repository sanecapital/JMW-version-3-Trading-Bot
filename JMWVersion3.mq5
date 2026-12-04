//+------------------------------------------------------------------+
//|                                                 JMW_Version3.mq5 |
//|                     JMW Strategy EA - Limit Entry & Trend Modes  |
//+------------------------------------------------------------------+
#property copyright "JMW Strategy Automation"
#property version   "3.00"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

enum ENUM_LOT_MODE
  {
   LOT_AUTO_RISK = 0, // Auto-Calculate Lot Size (% of Balance)
   LOT_FIXED     = 1  // Use Fixed Custom Lot Size
  };

enum ENUM_TRADE_DIR
  {
   DIR_BOTH      = 0, // Both Buy and Sell Setups
   DIR_BUY_ONLY  = 1, // Buy Setups Only
   DIR_SELL_ONLY = 2  // Sell Setups Only
  };

enum ENUM_BIAS_MODE
  {
   BIAS_EMA      = 0, // Fast & Slow EMA Trend (More Trades)
   BIAS_FRACTAL  = 1, // Strict HH/HL Fractal Structure (Fewer Trades)
   BIAS_NONE     = 2  // No HTF Filter (Trade All 4H/1H Sweeps)
  };

//--- 1. Risk & Lot Size Settings
input group "=== 1. Risk & Lot Size Settings ==="
input ENUM_LOT_MODE   InpLotMode        = LOT_AUTO_RISK; // Position Sizing Mode
input double          InpRiskPercent    = 0.5;           // Risk Per Trade (% of Balance)
input double          InpFixedLotSize   = 0.10;          // Fixed Lot Size (if Fixed Mode selected)
input double          InpMinRR          = 2.0;           // Minimum Risk-to-Reward Ratio
input int             InpSLBufferPoints = 30;            // Stop Loss Buffer Beyond Sweep Wick (Points)

//--- 2. Timeframe & Trend Filter Settings
input group "=== 2. Timeframe & Trend Filter ==="
input ENUM_TIMEFRAMES InpBiasTF         = PERIOD_H4;     // Higher Timeframe for Trend Bias (H4 or D1)
input ENUM_TIMEFRAMES InpExecTF         = PERIOD_H1;     // Execution Timeframe (H1, M30, or H4)
input ENUM_BIAS_MODE  InpBiasMode       = BIAS_EMA;      // Trend Bias Detection Method
input int             InpFastEMA        = 20;            // Bias TF Fast EMA Period
input int             InpSlowEMA        = 50;            // Bias TF Slow EMA Period
input ENUM_TRADE_DIR  InpTradeDirection = DIR_BOTH;      // Allowed Trade Directions

//--- 3. Strategy Structure & Limit Entry Settings
input group "=== 3. Structure, FVG & Golden Pocket ==="
input int             InpExecSwingBars  = 2;             // Execution TF Swing Fractal Bars
input int             InpScanLookback   = 40;            // Bars to Look Back for Sweep & BOS
input double          InpFibEntryLevel  = 0.618;         // Limit Order Fibonacci Entry (0.618 = Golden Pocket)
input bool            InpRequireFVG     = true;          // Require FVG in Impulse Leg (No Overlap Needed)
input int             InpOrderExpiryBars= 12;            // Cancel Unfilled Limit Order After X Bars
input int             InpMaxSpreadPts   = 30;            // Maximum Allowed Spread (Points)
input ulong           InpMagicNumber    = 20261202;      // Unique EA Magic Number
input string          InpTradeComment   = "JMW_v3";      // Order Comment

datetime lastExecBarTime = 0;
datetime lastSweepBarTime = 0;
int      fastEmaHandle = INVALID_HANDLE;
int      slowEmaHandle = INVALID_HANDLE;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
  {
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(15);

   fastEmaHandle = iMA(_Symbol, InpBiasTF, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   slowEmaHandle = iMA(_Symbol, InpBiasTF, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);

   if(fastEmaHandle == INVALID_HANDLE || slowEmaHandle == INVALID_HANDLE)
      return(INIT_FAILED);

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   IndicatorRelease(fastEmaHandle);
   IndicatorRelease(slowEmaHandle);
  }

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
   datetime currentBarTime = iTime(_Symbol, InpExecTF, 0);
   if(currentBarTime == lastExecBarTime)
      return;
   lastExecBarTime = currentBarTime;

   // Do not place new orders if a position or pending limit order is already active
   if(HasOpenPositionOrOrder())
      return;

   if(SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpreadPts)
      return;

   int trendBias = GetTrendBias();

   if((trendBias == 1 || trendBias == 2) && (InpTradeDirection == DIR_BOTH || InpTradeDirection == DIR_BUY_ONLY))
      ScanAndPlaceBullishLimit();

   if((trendBias == -1 || trendBias == 2) && (InpTradeDirection == DIR_BOTH || InpTradeDirection == DIR_SELL_ONLY))
      ScanAndPlaceBearishLimit();
  }

//+------------------------------------------------------------------+
//| Step 1: Higher Timeframe Trend Bias (EMA, Fractal, or None)      |
//+------------------------------------------------------------------+
int GetTrendBias()
  {
   if(InpBiasMode == BIAS_NONE)
      return 2; // Allows both directions

   if(InpBiasMode == BIAS_EMA)
     {
      double fastVal[], slowVal[];
      ArraySetAsSeries(fastVal, true);
      ArraySetAsSeries(slowVal, true);
      if(CopyBuffer(fastEmaHandle, 0, 1, 1, fastVal) < 1) return 0;
      if(CopyBuffer(slowEmaHandle, 0, 1, 1, slowVal) < 1) return 0;

      double biasClose = iClose(_Symbol, InpBiasTF, 1);
      if(fastVal[0] > slowVal[0] && biasClose > fastVal[0]) return 1;
      if(fastVal[0] < slowVal[0] && biasClose < fastVal[0]) return -1;
      return 0;
     }

   // BIAS_FRACTAL mode
   double high0 = 0.0, high1 = 0.0, low0 = 0.0, low1 = 0.0;
   int hCount = 0, lCount = 0;

   for(int i = InpExecSwingBars + 1; i < 120; i++)
     {
      if(hCount < 2 && IsSwingHigh(InpBiasTF, i, InpExecSwingBars))
        {
         if(hCount == 0) high0 = iHigh(_Symbol, InpBiasTF, i);
         else            high1 = iHigh(_Symbol, InpBiasTF, i);
         hCount++;
        }
      if(lCount < 2 && IsSwingLow(InpBiasTF, i, InpExecSwingBars))
        {
         if(lCount == 0) low0 = iLow(_Symbol, InpBiasTF, i);
         else            low1 = iLow(_Symbol, InpBiasTF, i);
         lCount++;
        }
      if(hCount >= 2 && lCount >= 2)
         break;
     }

   if(hCount < 2 || lCount < 2) return 0;
   if(high0 > high1 && low0 > low1) return 1;
   if(high0 < high1 && low0 < low1) return -1;
   return 0;
  }
//+------------------------------------------------------------------+
//| Steps 2-4: Bullish Sweep + BOS + FVG -> Place Buy Limit at 0.618 |
//+------------------------------------------------------------------+
void ScanAndPlaceBullishLimit()
  {
   int sweptLowIdx = -1;
   for(int i = InpExecSwingBars + 2; i < InpScanLookback; i++)
     {
      if(IsSwingLow(InpExecTF, i, InpExecSwingBars))
        {
         sweptLowIdx = i;
         break;
        }
     }
   if(sweptLowIdx == -1) return;

   double poolLow = iLow(_Symbol, InpExecTF, sweptLowIdx);

   double lowestSweep = DBL_MAX;
   int sweepBarIdx = -1;
   for(int j = 2; j < sweptLowIdx; j++)
     {
      double l = iLow(_Symbol, InpExecTF, j);
      if(l < poolLow && l < lowestSweep)
        {
         lowestSweep = l;
         sweepBarIdx = j;
        }
     }
   if(sweepBarIdx == -1) return;

   // Prevent placing duplicate orders from the exact same sweep candle
   datetime sweepTime = iTime(_Symbol, InpExecTF, sweepBarIdx);
   if(sweepTime == lastSweepBarTime) return;

   // Find BOS level (highest high between sweptLowIdx and sweepBarIdx)
   double bosLevel = 0.0;
   for(int m = sweepBarIdx; m <= sweptLowIdx; m++)
     {
      double h = iHigh(_Symbol, InpExecTF, m);
      if(h > bosLevel) bosLevel = h;
     }

   // Confirm bar 1 closed above bosLevel
   if(iClose(_Symbol, InpExecTF, 1) <= bosLevel) return;

   // Verify an FVG exists anywhere in the impulse leg (no overlap required)
   bool hasFVG = false;
   for(int k = 1; k <= sweepBarIdx; k++)
     {
      if(iLow(_Symbol, InpExecTF, k) > iHigh(_Symbol, InpExecTF, k + 2))
        {
         hasFVG = true;
         break;
        }
     }
   if(InpRequireFVG && !hasFVG) return;

   // Calculate Golden Pocket Limit Entry, SL, and TP
   double point      = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digits     = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double impulseHigh= iHigh(_Symbol, InpExecTF, 1);
   double range      = impulseHigh - lowestSweep;

   double entryPrice = NormalizeDouble(impulseHigh - (range * InpFibEntryLevel), digits);
   double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // Buy Limit must sit below current Ask price
   if(entryPrice >= currentAsk - (10 * point)) return;

   double sl         = NormalizeDouble(lowestSweep - (InpSLBufferPoints * point), digits);
   double slDistance = entryPrice - sl;
   if(slDistance <= 0) return;

   double minTP      = entryPrice + (slDistance * InpMinRR);
   double tp         = NormalizeDouble(MathMax(impulseHigh, minTP), digits);
   double lots       = CalculateLotSize(slDistance);
   if(lots <= 0) return;

   datetime expiration = iTime(_Symbol, InpExecTF, 0) + (InpOrderExpiryBars * PeriodSeconds(InpExecTF));

   if(trade.BuyLimit(lots, entryPrice, _Symbol, sl, tp, ORDER_TIME_SPECIFIED, expiration, InpTradeComment))
      lastSweepBarTime = sweepTime;
  }

//+------------------------------------------------------------------+
//| Steps 2-4: Bearish Sweep + BOS + FVG -> Place Sell Limit at 0.618|
//+------------------------------------------------------------------+
void ScanAndPlaceBearishLimit()
  {
   int sweptHighIdx = -1;
   for(int i = InpExecSwingBars + 2; i < InpScanLookback; i++)
     {
      if(IsSwingHigh(InpExecTF, i, InpExecSwingBars))
        {
         sweptHighIdx = i;
         break;
        }
     }
   if(sweptHighIdx == -1) return;

   double poolHigh = iHigh(_Symbol, InpExecTF, sweptHighIdx);

   double highestSweep = 0.0;
   int sweepBarIdx = -1;
   for(int j = 2; j < sweptHighIdx; j++)
     {
      double h = iHigh(_Symbol, InpExecTF, j);
      if(h > poolHigh && h > highestSweep)
        {
         highestSweep = h;
         sweepBarIdx  = j;
        }
     }
   if(sweepBarIdx == -1) return;

   datetime sweepTime = iTime(_Symbol, InpExecTF, sweepBarIdx);
   if(sweepTime == lastSweepBarTime) return;

   double bosLevel = DBL_MAX;
   for(int m = sweepBarIdx; m <= sweptHighIdx; m++)
     {
      double l = iLow(_Symbol, InpExecTF, m);
      if(l < bosLevel) bosLevel = l;
     }

   if(iClose(_Symbol, InpExecTF, 1) >= bosLevel) return;

   bool hasFVG = false;
   for(int k = 1; k <= sweepBarIdx; k++)
     {
      if(iHigh(_Symbol, InpExecTF, k) < iLow(_Symbol, InpExecTF, k + 2))
        {
         hasFVG = true;
         break;
        }
     }
   if(InpRequireFVG && !hasFVG) return;

   double point      = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digits     = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double impulseLow = iLow(_Symbol, InpExecTF, 1);
   double range      = highestSweep - impulseLow;

   double entryPrice = NormalizeDouble(impulseLow + (range * InpFibEntryLevel), digits);
   double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // Sell Limit must sit above current Bid price
   if(entryPrice <= currentBid + (10 * point)) return;

   double sl         = NormalizeDouble(highestSweep + (InpSLBufferPoints * point), digits);
   double slDistance = sl - entryPrice;
   if(slDistance <= 0) return;

   double minTP      = entryPrice - (slDistance * InpMinRR);
   double tp         = NormalizeDouble(MathMin(impulseLow, minTP), digits);
   double lots       = CalculateLotSize(slDistance);
   if(lots <= 0) return;

   datetime expiration = iTime(_Symbol, InpExecTF, 0) + (InpOrderExpiryBars * PeriodSeconds(InpExecTF));

   if(trade.SellLimit(lots, entryPrice, _Symbol, sl, tp, ORDER_TIME_SPECIFIED, expiration, InpTradeComment))
      lastSweepBarTime = sweepTime;
  }

//+------------------------------------------------------------------+
//| Dynamic or Fixed Lot Size Calculation                            |
//+------------------------------------------------------------------+
double CalculateLotSize(double slDistance)
  {
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   double rawLots = InpFixedLotSize;

   if(InpLotMode == LOT_AUTO_RISK)
     {
      double balance   = AccountInfoDouble(ACCOUNT_BALANCE);
      double riskMoney = balance * (InpRiskPercent / 100.0);
      double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

      if(tickValue <= 0 || tickSize <= 0 || slDistance <= 0)
         return 0.0;

      double slTicks = slDistance / tickSize;
      rawLots        = riskMoney / (slTicks * tickValue);
     }

   double lots = MathFloor(rawLots / lotStep) * lotStep;
   if(lots < minLot) lots = minLot;
   if(lots > maxLot) lots = maxLot;

   return NormalizeDouble(lots, 2);
  }

//+------------------------------------------------------------------+
//| Helper Functions                                                 |
//+------------------------------------------------------------------+
bool IsSwingHigh(ENUM_TIMEFRAMES tf, int bar, int strength)
  {
   double centerHigh = iHigh(_Symbol, tf, bar);
   for(int i = 1; i <= strength; i++)
     {
      if(iHigh(_Symbol, tf, bar - i) >= centerHigh || iHigh(_Symbol, tf, bar + i) > centerHigh)
         return false;
     }
   return true;
  }

bool IsSwingLow(ENUM_TIMEFRAMES tf, int bar, int strength)
  {
   double centerLow = iLow(_Symbol, tf, bar);
   for(int i = 1; i <= strength; i++)
     {
      if(iLow(_Symbol, tf, bar - i) <= centerLow || iLow(_Symbol, tf, bar + i) < centerLow)
         return false;
     }
   return true;
  }

bool HasOpenPositionOrOrder()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
            return true;
        }
     }
   for(int j = OrdersTotal() - 1; j >= 0; j--)
     {
      ulong ticket = OrderGetTicket(j);
      if(OrderSelect(ticket))
        {
         if(OrderGetString(ORDER_SYMBOL) == _Symbol &&
            OrderGetInteger(ORDER_MAGIC) == InpMagicNumber)
            return true;
        }
     }
   return false;
  }
//+------------------------------------------------------------------+
