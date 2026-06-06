//+------------------------------------------------------------------+
//|                                          XauusdSmartMoney.mq5   |
//|                          XAU/USD Smart Money EA - H4/H1/M15     |
//|                  Market structure + multi-confluence strategy    |
//+------------------------------------------------------------------+
#property copyright "XauusdSmartMoney EA"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\SymbolInfo.mqh>

//--- Input parameters
input group "=== Risk Management ==="
input double RiskPercent    = 1.0;   // Risk per trade (%)
input int    MaxSL_Pips     = 80;    // Max allowed SL in pips
input double TP_Ratio       = 3.0;   // TP ratio relative to SL

input group "=== EMAs ==="
input int EMA_Fast  = 50;   // Fast EMA period
input int EMA_Mid   = 100;  // Mid EMA period
input int EMA_Slow  = 200;  // Slow EMA period

input group "=== RSI ==="
input int    RSI_Period  = 14;   // RSI period
input double RSI_BullMin = 50.0; // RSI bull zone minimum
input double RSI_BullMax = 60.0; // RSI bull zone maximum
input double RSI_BearMin = 40.0; // RSI bear zone minimum
input double RSI_BearMax = 50.0; // RSI bear zone maximum

input group "=== Market Structure ==="
input int    SwingLookback     = 20;    // Bars for swing detection
input double FiboLevel         = 0.5;   // Fibonacci retracement level
input double RoundNumberPips   = 50.0;  // Max distance to round number (pips)
input int    MinConfluences    = 3;     // Minimum confluences required

input group "=== Exhaustion Candles ==="
input double PinBarRatio   = 2.0;  // Min wick-to-body ratio for pin bar
input double DojiBodyRatio = 0.10; // Max body-to-range ratio for doji

input group "=== M/W Pattern ==="
input int    PatternLookback  = 30;    // M15 bars to search for pattern
input double PatternTolerance = 0.002; // Double top/bottom tolerance (0.2%)

//--- Global handles
int h_EMA_Fast_H4, h_EMA_Mid_H4, h_EMA_Slow_H4;
int h_RSI_H4, h_RSI_M15;

//--- Trade object
CTrade Trade;
CSymbolInfo SymInfo;

//--- State tracking
datetime lastBarTimeH4 = 0;
datetime lastBarTimeM15 = 0;
bool tradeEnteredThisBar = false;

//--- Bias and structure state
int    dominantBias    = 0;   // 1=bullish, -1=bearish, 0=none
double retracementLow  = 0;
double retracementHigh = 0;
double lastRetracementCandleHigh = 0;
double lastRetracementCandleLow  = 0;
double swingHigh1 = 0, swingHigh2 = 0; // latest, previous
double swingLow1  = 0, swingLow2  = 0;
double impulseStart = 0, impulseEnd = 0;
double fiboZone     = 0;

//--- Visual object names prefix
string OBJ_PREFIX = "SMM_";

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   if(!SymInfo.Name(_Symbol))
   {
      Print("ERROR: Cannot initialize symbol info");
      return INIT_FAILED;
   }

   // H4 EMA handles
   h_EMA_Fast_H4 = iMA(_Symbol, PERIOD_H4, EMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
   h_EMA_Mid_H4  = iMA(_Symbol, PERIOD_H4, EMA_Mid,  0, MODE_EMA, PRICE_CLOSE);
   h_EMA_Slow_H4 = iMA(_Symbol, PERIOD_H4, EMA_Slow, 0, MODE_EMA, PRICE_CLOSE);
   h_RSI_H4      = iRSI(_Symbol, PERIOD_H4,  RSI_Period, PRICE_CLOSE);
   h_RSI_M15     = iRSI(_Symbol, PERIOD_M15, RSI_Period, PRICE_CLOSE);

   if(h_EMA_Fast_H4 == INVALID_HANDLE || h_EMA_Mid_H4 == INVALID_HANDLE ||
      h_EMA_Slow_H4 == INVALID_HANDLE || h_RSI_H4 == INVALID_HANDLE ||
      h_RSI_M15 == INVALID_HANDLE)
   {
      Print("ERROR: Failed to create indicator handles");
      return INIT_FAILED;
   }

   Trade.SetExpertMagicNumber(202401);
   Trade.SetDeviationInPoints(30);
   Trade.SetTypeFilling(ORDER_FILLING_FOK);

   Print("XauusdSmartMoney EA initialized successfully");
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   IndicatorRelease(h_EMA_Fast_H4);
   IndicatorRelease(h_EMA_Mid_H4);
   IndicatorRelease(h_EMA_Slow_H4);
   IndicatorRelease(h_RSI_H4);
   IndicatorRelease(h_RSI_M15);
   ObjectsDeleteAll(0, OBJ_PREFIX);
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   // --- H4 bar logic ---
   datetime currentBarH4 = iTime(_Symbol, PERIOD_H4, 0);
   if(currentBarH4 != lastBarTimeH4)
   {
      lastBarTimeH4 = currentBarH4;
      tradeEnteredThisBar = false;
      DetectSwings();
      DetectImpulse();
      DrawVisuals();
      PrintH4Analysis();
   }

   // --- M15 bar logic ---
   datetime currentBarM15 = iTime(_Symbol, PERIOD_M15, 0);
   if(currentBarM15 != lastBarTimeM15)
   {
      lastBarTimeM15 = currentBarM15;

      // Only look for entries if no open trade and bias exists
      if(!HasOpenTrade() && dominantBias != 0 && !tradeEnteredThisBar)
      {
         double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(IsInRetestZone(price))
         {
            if(!IsInvalidated())
            {
               int confluences = 0;
               string activeConf = CountConfluences(confluences);

               PrintFormat("[M15] Price in retest zone. Confluences: %d (%s)", confluences, activeConf);

               if(confluences >= MinConfluences)
               {
                  double slDist = 0;
                  double slPrice = 0, tpPrice = 0;
                  if(CalculateSLTP(slDist, slPrice, tpPrice))
                  {
                     double pipSize   = GetPipSize();
                     double slPips    = slDist / pipSize;
                     if(slPips <= MaxSL_Pips)
                     {
                        double lots = CalculateLotSize(slDist);
                        OpenTrade(lots, slPrice, tpPrice, confluences, activeConf);
                        tradeEnteredThisBar = true;
                     }
                     else
                        PrintFormat("[SKIP] SL too large: %.1f pips (max %d)", slPips, MaxSL_Pips);
                  }
               }
            }
            else
               Print("[SKIP] Retracement candle body broken — setup invalidated");
         }
      }
      DrawVisuals(); // refresh panel on each M15 bar
   }
}

//+------------------------------------------------------------------+
//| Returns pip size for XAU/USD                                     |
//+------------------------------------------------------------------+
double GetPipSize()
{
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   // XAU/USD typically has tickSize = 0.01; one pip = 0.10
   double pipSize = tickSize * 10.0;
   if(pipSize <= 0) pipSize = 0.10;
   return pipSize;
}

//+------------------------------------------------------------------+
//| Normalize price to tick size                                     |
//+------------------------------------------------------------------+
double NormalizeToTick(double price)
{
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0) tickSize = 0.01;
   return MathRound(price / tickSize) * tickSize;
}

//+------------------------------------------------------------------+
//| Detect last and second-last swing highs/lows in H4              |
//+------------------------------------------------------------------+
void DetectSwings()
{
   int bars = SwingLookback * 3;
   MqlRates rates[];
   if(CopyRates(_Symbol, PERIOD_H4, 1, bars, rates) < bars) return;

   int highCount = 0, lowCount = 0;
   swingHigh1 = swingHigh2 = swingLow1 = swingLow2 = 0;

   for(int i = SwingLookback; i < bars - SwingLookback; i++)
   {
      bool isHigh = true, isLow = true;
      for(int j = 1; j <= SwingLookback; j++)
      {
         if(rates[i].high <= rates[i-j].high || rates[i].high <= rates[i+j].high) isHigh = false;
         if(rates[i].low  >= rates[i-j].low  || rates[i].low  >= rates[i+j].low)  isLow  = false;
      }
      if(isHigh)
      {
         highCount++;
         if(highCount == 1) swingHigh1 = rates[i].high;
         else if(highCount == 2) { swingHigh2 = rates[i].high; }
      }
      if(isLow)
      {
         lowCount++;
         if(lowCount == 1) swingLow1 = rates[i].low;
         else if(lowCount == 2) { swingLow2 = rates[i].low; }
      }
      if(highCount >= 2 && lowCount >= 2) break;
   }
}

//+------------------------------------------------------------------+
//| Detect dominant impulse and set bias                             |
//+------------------------------------------------------------------+
void DetectImpulse()
{
   double emaFast[], emaMid[], emaSlow[], rsiH4[];
   ArraySetAsSeries(emaFast, true);
   ArraySetAsSeries(emaMid,  true);
   ArraySetAsSeries(emaSlow, true);
   ArraySetAsSeries(rsiH4,   true);

   if(CopyBuffer(h_EMA_Fast_H4, 0, 1, 3, emaFast) < 3) return;
   if(CopyBuffer(h_EMA_Mid_H4,  0, 1, 3, emaMid)  < 3) return;
   if(CopyBuffer(h_EMA_Slow_H4, 0, 1, 3, emaSlow) < 3) return;
   if(CopyBuffer(h_RSI_H4,      0, 1, 3, rsiH4)   < 3) return;

   double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   bool bullishEMA = (price > emaFast[0]) && (emaFast[0] > emaMid[0]) && (emaMid[0] > emaSlow[0]);
   bool bearishEMA = (price < emaFast[0]) && (emaFast[0] < emaMid[0]) && (emaMid[0] < emaSlow[0]);
   bool rsiAbove50 = (rsiH4[0] >= RSI_BullMin && rsiH4[0] <= RSI_BullMax);
   bool rsiBelow50 = (rsiH4[0] >= RSI_BearMin && rsiH4[0] <= RSI_BearMax);

   int prevBias = dominantBias;

   if(bullishEMA && rsiAbove50)
   {
      dominantBias = 1;
      impulseStart = swingLow2;
      impulseEnd   = swingHigh1;
      fiboZone     = impulseEnd - (impulseEnd - impulseStart) * FiboLevel;
   }
   else if(bearishEMA && rsiBelow50)
   {
      dominantBias = -1;
      impulseStart = swingHigh2;
      impulseEnd   = swingLow1;
      fiboZone     = impulseEnd + (impulseStart - impulseEnd) * FiboLevel;
   }
   else
      dominantBias = 0;

   // Store retracement candle (last confirmed H4 closed bar, index=1)
   MqlRates r[];
   if(CopyRates(_Symbol, PERIOD_H4, 1, 1, r) == 1)
   {
      lastRetracementCandleHigh = r[0].high;
      lastRetracementCandleLow  = r[0].low;
   }

   if(prevBias != dominantBias)
      PrintFormat("[H4] Bias changed to: %s | EMA50=%.2f EMA100=%.2f EMA200=%.2f RSI=%.1f",
                  dominantBias == 1 ? "BULLISH" : dominantBias == -1 ? "BEARISH" : "NEUTRAL",
                  emaFast[0], emaMid[0], emaSlow[0], rsiH4[0]);
}

//+------------------------------------------------------------------+
//| Check if price is in one of the retest zones                    |
//+------------------------------------------------------------------+
bool IsInRetestZone(double price)
{
   double pip = GetPipSize();
   double tolerance = 5.0 * pip; // ±5 pips tolerance for zone touch

   if(dominantBias == 1) // bullish — retest at previous low or fibo
   {
      bool atSwingLow = (swingLow2 > 0 && MathAbs(price - swingLow2) <= tolerance);
      bool atFibo     = (fiboZone  > 0 && MathAbs(price - fiboZone)  <= tolerance);
      return atSwingLow || atFibo;
   }
   else if(dominantBias == -1) // bearish — retest at previous high or fibo
   {
      bool atSwingHigh = (swingHigh2 > 0 && MathAbs(price - swingHigh2) <= tolerance);
      bool atFibo      = (fiboZone   > 0 && MathAbs(price - fiboZone)   <= tolerance);
      return atSwingHigh || atFibo;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Check if the retracement candle has been body-broken             |
//+------------------------------------------------------------------+
bool IsInvalidated()
{
   MqlRates r[];
   if(CopyRates(_Symbol, PERIOD_H4, 1, 1, r) < 1) return false;
   double closePrice = r[0].close;

   if(dominantBias == 1 && closePrice < lastRetracementCandleLow)  return true;
   if(dominantBias == -1 && closePrice > lastRetracementCandleHigh) return true;
   return false;
}

//+------------------------------------------------------------------+
//| Count active confluences and return their names                  |
//+------------------------------------------------------------------+
string CountConfluences(int &count)
{
   count = 0;
   string active = "";

   double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   if(IsNearRoundNumber(price))   { count++; active += "Round "; }
   if(IsEMATouched(price))        { count++; active += "EMA "; }
   if(IsRSIValid())               { count++; active += "RSI50 "; }
   if(IsExhaustionCandle())       { count++; active += "Exhaust "; }
   if(DetectMWPattern())          { count++; active += "MW "; }
   if(DetectM15Structure())       { count++; active += "M15Struct "; }

   return active;
}

//+------------------------------------------------------------------+
//| Confluence 1: Near round number (XX00 or XX50)                  |
//+------------------------------------------------------------------+
bool IsNearRoundNumber(double price)
{
   double pip      = GetPipSize();
   double maxDist  = RoundNumberPips * pip;
   double rounded  = MathFloor(price / 100.0) * 100.0;  // nearest XX00

   // Check XX00
   if(MathAbs(price - rounded) <= maxDist)                return true;
   // Check XX50
   if(MathAbs(price - (rounded + 50.0)) <= maxDist)       return true;
   if(MathAbs(price - (rounded - 50.0)) <= maxDist)       return true;
   return false;
}

//+------------------------------------------------------------------+
//| Confluence 2: EMA touch and reaction on H1                      |
//+------------------------------------------------------------------+
bool IsEMATouched(double price)
{
   int hEMA50  = iMA(_Symbol, PERIOD_H1, EMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
   int hEMA100 = iMA(_Symbol, PERIOD_H1, EMA_Mid,  0, MODE_EMA, PRICE_CLOSE);
   int hEMA200 = iMA(_Symbol, PERIOD_H1, EMA_Slow, 0, MODE_EMA, PRICE_CLOSE);

   double ema50[], ema100[], ema200[];
   ArraySetAsSeries(ema50,  true);
   ArraySetAsSeries(ema100, true);
   ArraySetAsSeries(ema200, true);

   bool touched = false;
   double pip = GetPipSize();
   double tol = 5.0 * pip;

   if(CopyBuffer(hEMA50,  0, 1, 1, ema50)  == 1 && MathAbs(price - ema50[0])  <= tol) touched = true;
   if(CopyBuffer(hEMA100, 0, 1, 1, ema100) == 1 && MathAbs(price - ema100[0]) <= tol) touched = true;
   if(CopyBuffer(hEMA200, 0, 1, 1, ema200) == 1 && MathAbs(price - ema200[0]) <= tol) touched = true;

   IndicatorRelease(hEMA50);
   IndicatorRelease(hEMA100);
   IndicatorRelease(hEMA200);

   return touched;
}

//+------------------------------------------------------------------+
//| Confluence 3: RSI at level 50 on M15                            |
//+------------------------------------------------------------------+
bool IsRSIValid()
{
   double rsiM15[];
   ArraySetAsSeries(rsiM15, true);
   if(CopyBuffer(h_RSI_M15, 0, 1, 3, rsiM15) < 3) return false;

   // RSI touched 50 zone (within ±3 points) or bouncing from it
   bool nearFifty = (MathAbs(rsiM15[0] - 50.0) <= 3.0 ||
                     MathAbs(rsiM15[1] - 50.0) <= 3.0);
   return nearFifty;
}

//+------------------------------------------------------------------+
//| Confluence 4: Exhaustion candle (pin bar or doji) on M15        |
//+------------------------------------------------------------------+
bool IsExhaustionCandle()
{
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, PERIOD_M15, 1, 3, r) < 3) return false;

   for(int i = 0; i < 3; i++)
   {
      double body  = MathAbs(r[i].close - r[i].open);
      double range = r[i].high - r[i].low;
      if(range <= 0) continue;

      double upperWick = r[i].high  - MathMax(r[i].open, r[i].close);
      double lowerWick = MathMin(r[i].open, r[i].close) - r[i].low;

      // Doji
      if(body / range <= DojiBodyRatio) return true;

      // Bullish pin bar (long lower wick)
      if(dominantBias == 1 && body > 0 && lowerWick / body >= PinBarRatio) return true;

      // Bearish pin bar (long upper wick)
      if(dominantBias == -1 && body > 0 && upperWick / body >= PinBarRatio) return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Confluence 5: Double top (M) or double bottom (W) on M15        |
//+------------------------------------------------------------------+
bool DetectMWPattern()
{
   MqlRates r[];
   ArraySetAsSeries(r, true);
   int bars = PatternLookback;
   if(CopyRates(_Symbol, PERIOD_M15, 1, bars, r) < bars) return false;

   // Find two local peaks or two local troughs
   double peak1 = 0, peak2 = 0, trough1 = 0, trough2 = 0;
   int peakCount = 0, troughCount = 0;

   for(int i = 2; i < bars - 2; i++)
   {
      // Local high
      if(r[i].high > r[i-1].high && r[i].high > r[i-2].high &&
         r[i].high > r[i+1].high && r[i].high > r[i+2].high)
      {
         peakCount++;
         if(peakCount == 1) peak1 = r[i].high;
         else if(peakCount == 2) { peak2 = r[i].high; break; }
      }
   }

   for(int i = 2; i < bars - 2; i++)
   {
      if(r[i].low < r[i-1].low && r[i].low < r[i-2].low &&
         r[i].low < r[i+1].low && r[i].low < r[i+2].low)
      {
         troughCount++;
         if(troughCount == 1) trough1 = r[i].low;
         else if(troughCount == 2) { trough2 = r[i].low; break; }
      }
   }

   // Double top (M): two peaks at similar level → bearish
   if(dominantBias == -1 && peakCount >= 2 && peak1 > 0 && peak2 > 0)
   {
      double tolerance = peak1 * PatternTolerance;
      if(MathAbs(peak1 - peak2) <= tolerance) return true;
   }

   // Double bottom (W): two troughs at similar level → bullish
   if(dominantBias == 1 && troughCount >= 2 && trough1 > 0 && trough2 > 0)
   {
      double tolerance = trough1 * PatternTolerance;
      if(MathAbs(trough1 - trough2) <= tolerance) return true;
   }

   return false;
}

//+------------------------------------------------------------------+
//| Confluence 6: M15 forms its own last/second-last high/low       |
//+------------------------------------------------------------------+
bool DetectM15Structure()
{
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, PERIOD_M15, 1, PatternLookback, r) < PatternLookback) return false;

   int highCount = 0, lowCount = 0;
   double h1 = 0, h2 = 0, l1 = 0, l2 = 0;

   for(int i = 3; i < PatternLookback - 3; i++)
   {
      bool isH = r[i].high > r[i-1].high && r[i].high > r[i-2].high &&
                 r[i].high > r[i+1].high && r[i].high > r[i+2].high;
      bool isL = r[i].low < r[i-1].low && r[i].low < r[i-2].low &&
                 r[i].low < r[i+1].low && r[i].low < r[i+2].low;

      if(isH) { highCount++; if(highCount == 1) h1 = r[i].high; else if(highCount == 2) h2 = r[i].high; }
      if(isL) { lowCount++;  if(lowCount  == 1) l1 = r[i].low;  else if(lowCount  == 2) l2 = r[i].low; }
      if(highCount >= 2 && lowCount >= 2) break;
   }

   // For bullish: higher lows (l1 > l2 means recent low is higher → bullish M15 structure)
   if(dominantBias == 1 && highCount >= 2 && lowCount >= 2 && h1 > h2 && l1 > l2) return true;

   // For bearish: lower highs and lower lows
   if(dominantBias == -1 && highCount >= 2 && lowCount >= 2 && h1 < h2 && l1 < l2) return true;

   return false;
}

//+------------------------------------------------------------------+
//| Get SL/TP based on M15 pattern extreme                           |
//+------------------------------------------------------------------+
bool CalculateSLTP(double &slDist, double &slPrice, double &tpPrice)
{
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, PERIOD_M15, 1, PatternLookback, r) < PatternLookback) return false;

   double spread  = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double ask     = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid     = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   if(dominantBias == 1)
   {
      // SL below the lowest low of the M15 pattern
      double lowest = r[0].low;
      for(int i = 0; i < PatternLookback; i++)
         if(r[i].low < lowest) lowest = r[i].low;

      slPrice = NormalizeToTick(lowest - GetPipSize() * 3); // small buffer
      slDist  = ask - slPrice;
      tpPrice = NormalizeToTick(ask + slDist * TP_Ratio);
   }
   else if(dominantBias == -1)
   {
      // SL above the highest high of the M15 pattern
      double highest = r[0].high;
      for(int i = 0; i < PatternLookback; i++)
         if(r[i].high > highest) highest = r[i].high;

      slPrice = NormalizeToTick(highest + GetPipSize() * 3);
      slDist  = slPrice - bid;
      tpPrice = NormalizeToTick(bid - slDist * TP_Ratio);
   }
   else
      return false;

   return (slDist > 0 && tpPrice > 0);
}

//+------------------------------------------------------------------+
//| Calculate lot size for 1% risk                                   |
//+------------------------------------------------------------------+
double CalculateLotSize(double slDist)
{
   double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmount = balance * RiskPercent / 100.0;

   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0) return 0.01;

   double slTicks = slDist / tickSize;
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   double lots = riskAmount / (slTicks * tickValue);
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(minLot, MathMin(maxLot, lots));

   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
//| Check if there is already an open trade by this EA               |
//+------------------------------------------------------------------+
bool HasOpenTrade()
{
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == 202401)
            return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Open trade with SL and TP                                        |
//+------------------------------------------------------------------+
void OpenTrade(double lots, double slPrice, double tpPrice, int confluences, string confNames)
{
   string comment = StringFormat("SMM|Conf:%d|%s|Bias:%s",
                                 confluences, confNames,
                                 dominantBias == 1 ? "BULL" : "BEAR");

   slPrice = NormalizeToTick(slPrice);
   tpPrice = NormalizeToTick(tpPrice);

   bool result = false;
   if(dominantBias == 1)
      result = Trade.Buy(lots, _Symbol, 0, slPrice, tpPrice, comment);
   else if(dominantBias == -1)
      result = Trade.Sell(lots, _Symbol, 0, slPrice, tpPrice, comment);

   if(result)
      PrintFormat("[TRADE OPENED] %s | Lots=%.2f SL=%.2f TP=%.2f Conf=%d (%s)",
                  dominantBias == 1 ? "BUY" : "SELL", lots, slPrice, tpPrice, confluences, confNames);
   else
      PrintFormat("[TRADE FAILED] Error: %d", GetLastError());
}

//+------------------------------------------------------------------+
//| Print H4 analysis to journal                                     |
//+------------------------------------------------------------------+
void PrintH4Analysis()
{
   PrintFormat("[H4 UPDATE] Bias=%s | SwingH1=%.2f SwingH2=%.2f | SwingL1=%.2f SwingL2=%.2f | Fibo50=%.2f",
               dominantBias == 1 ? "BULLISH" : dominantBias == -1 ? "BEARISH" : "NEUTRAL",
               swingHigh1, swingHigh2, swingLow1, swingLow2, fiboZone);
}

//+------------------------------------------------------------------+
//| GetFiboLevel utility                                             |
//+------------------------------------------------------------------+
double GetFiboLevel(double swingLow, double swingHigh, double level)
{
   return swingHigh - (swingHigh - swingLow) * level;
}

//+------------------------------------------------------------------+
//| Draw visual elements on chart                                    |
//+------------------------------------------------------------------+
void DrawVisuals()
{
   // Clean previous objects
   ObjectsDeleteAll(0, OBJ_PREFIX);

   double pip = GetPipSize();

   // Draw retest zones
   if(dominantBias == 1 && swingLow2 > 0)
   {
      DrawZone(OBJ_PREFIX + "ZoneLow", swingLow2 - pip * 5, swingLow2 + pip * 5, clrLightBlue);
      if(fiboZone > 0)
         DrawZone(OBJ_PREFIX + "ZoneFibo", fiboZone - pip * 5, fiboZone + pip * 5, clrLightGreen);
   }
   else if(dominantBias == -1 && swingHigh2 > 0)
   {
      DrawZone(OBJ_PREFIX + "ZoneHigh", swingHigh2 - pip * 5, swingHigh2 + pip * 5, clrLightSalmon);
      if(fiboZone > 0)
         DrawZone(OBJ_PREFIX + "ZoneFibo", fiboZone - pip * 5, fiboZone + pip * 5, clrLightYellow);
   }

   // Mark retracement candle
   datetime retTime = iTime(_Symbol, PERIOD_H4, 1);
   DrawHLine(OBJ_PREFIX + "RetHigh", lastRetracementCandleHigh, clrOrange, STYLE_DASH);
   DrawHLine(OBJ_PREFIX + "RetLow",  lastRetracementCandleLow,  clrOrange, STYLE_DASH);

   // Dashboard panel
   DrawPanel();
}

//+------------------------------------------------------------------+
//| Draw a horizontal zone (rectangle)                               |
//+------------------------------------------------------------------+
void DrawZone(string name, double priceFrom, double priceTo, color clr)
{
   datetime t1 = iTime(_Symbol, PERIOD_H4, SwingLookback * 2);
   datetime t2 = iTime(_Symbol, PERIOD_H4, 0) + PeriodSeconds(PERIOD_H4) * 20;

   if(ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, priceFrom, t2, priceTo))
   {
      ObjectSetInteger(0, name, OBJPROP_COLOR,   clr);
      ObjectSetInteger(0, name, OBJPROP_FILL,    true);
      ObjectSetInteger(0, name, OBJPROP_BACK,    true);
      ObjectSetInteger(0, name, OBJPROP_STYLE,   STYLE_SOLID);
      ObjectSetInteger(0, name, OBJPROP_WIDTH,   1);
   }
}

//+------------------------------------------------------------------+
//| Draw a horizontal line                                            |
//+------------------------------------------------------------------+
void DrawHLine(string name, double price, color clr, ENUM_LINE_STYLE style)
{
   if(ObjectCreate(0, name, OBJ_HLINE, 0, 0, price))
   {
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_STYLE, style);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
   }
}

//+------------------------------------------------------------------+
//| Draw dashboard panel in top-left corner                          |
//+------------------------------------------------------------------+
void DrawPanel()
{
   int confluences = 0;
   string confNames = CountConfluences(confluences);

   double slDist = 0, slPrice = 0, tpPrice = 0;
   CalculateSLTP(slDist, slPrice, tpPrice);
   double lots = (slDist > 0) ? CalculateLotSize(slDist) : 0;
   double pip  = GetPipSize();
   double slPips = (pip > 0) ? slDist / pip : 0;

   string biasStr = (dominantBias == 1) ? "BULLISH" : (dominantBias == -1) ? "BEARISH" : "NEUTRAL";
   color  biasClr = (dominantBias == 1) ? clrLime  : (dominantBias == -1) ? clrRed    : clrGray;

   string lines[];
   ArrayResize(lines, 7);
   lines[0] = "=== XauusdSmartMoney ===";
   lines[1] = "Bias:        " + biasStr;
   lines[2] = StringFormat("Confluences: %d / %d", confluences, MinConfluences);
   lines[3] = StringFormat("Active:      %s", confNames);
   lines[4] = StringFormat("SL:          %.2f pips", slPips);
   lines[5] = StringFormat("TP:          %.2f pips", slPips * TP_Ratio);
   lines[6] = StringFormat("Lot Size:    %.2f", lots);

   for(int i = 0; i < ArraySize(lines); i++)
   {
      string objName = OBJ_PREFIX + "Panel_" + IntegerToString(i);
      if(ObjectCreate(0, objName, OBJ_LABEL, 0, 0, 0))
      {
         ObjectSetInteger(0, objName, OBJPROP_CORNER,    CORNER_LEFT_UPPER);
         ObjectSetInteger(0, objName, OBJPROP_XDISTANCE, 10);
         ObjectSetInteger(0, objName, OBJPROP_YDISTANCE, 15 + i * 18);
         ObjectSetString( 0, objName, OBJPROP_TEXT,      lines[i]);
         ObjectSetInteger(0, objName, OBJPROP_FONTSIZE,  9);
         ObjectSetInteger(0, objName, OBJPROP_COLOR,     i == 1 ? biasClr : clrWhite);
         ObjectSetString( 0, objName, OBJPROP_FONT,      "Courier New");
         ObjectSetInteger(0, objName, OBJPROP_BACK,      false);
      }
   }
}
//+------------------------------------------------------------------+
