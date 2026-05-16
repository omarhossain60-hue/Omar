//+------------------------------------------------------------------+
//|                                               Estrategia.mqh     |
//|   Logica Smart Money Concepts + confluencia multi-timeframe       |
//|   Tendencia: H4 (estructura) y H1 (EMA50/200, OB, FVG)            |
//|   Entrada  : M15 / M5 (RSI, MACD, ATR, vela, volumen)             |
//+------------------------------------------------------------------+
#property strict

//--- Resultado del analisis de la estrategia
struct SenalTrading
  {
   bool     valida;
   int      tipo;          // ORDER_TYPE_BUY / ORDER_TYPE_SELL
   double   precio;
   double   zona_low;      // limites de la zona OB/FVG
   double   zona_high;
   double   atr;
   string   motivo;
  };

//+------------------------------------------------------------------+
//| Clase principal de la estrategia                                 |
//+------------------------------------------------------------------+
class CEstrategia
  {
private:
   string            m_simbolo;
   double            m_atr_min;

   int               m_h1_ema50;
   int               m_h1_ema200;
   int               m_m15_rsi;
   int               m_m15_macd;
   int               m_m15_atr;
   int               m_m15_bb;

   //--- Lectura de un buffer de indicador
   bool              Buffer(int handle,int buf,int cant,double &dst[]);
   //--- Estructura de mercado sobre un timeframe
   string            EstructuraMercado(ENUM_TIMEFRAMES tf,int velas);
   //--- Order Blocks y Fair Value Gaps en H1
   bool              OrderBlock(bool alcista,double &low,double &high);
   bool              FairValueGap(bool alcista,double &mn,double &mx);
   //--- Velas de confirmacion
   bool              VelaAlcista(ENUM_TIMEFRAMES tf);
   bool              VelaBajista(ENUM_TIMEFRAMES tf);
   //--- RSI / MACD
   bool              RsiSaleSobreventa();
   bool              RsiSaleSobrecompra();
   bool              MacdCruceAlcista();
   bool              MacdCruceBajista();
   //--- Filtros
   bool              RangoLateral();
   bool              AtrSuficiente(double &atr_out);

public:
                     CEstrategia(void){};
   bool              Inicializar(string simbolo,double atr_minimo);
   void              Liberar(void);
   SenalTrading      Analizar(void);
   bool              SenalContrariaFuerte(int tipo_abierto);
  };

//+------------------------------------------------------------------+
bool CEstrategia::Inicializar(string simbolo,double atr_minimo)
  {
   m_simbolo  = simbolo;
   m_atr_min  = atr_minimo;

   m_h1_ema50  = iMA(m_simbolo, PERIOD_H1, 50, 0, MODE_EMA, PRICE_CLOSE);
   m_h1_ema200 = iMA(m_simbolo, PERIOD_H1, 200, 0, MODE_EMA, PRICE_CLOSE);
   m_m15_rsi   = iRSI(m_simbolo, PERIOD_M15, 14, PRICE_CLOSE);
   m_m15_macd  = iMACD(m_simbolo, PERIOD_M15, 12, 26, 9, PRICE_CLOSE);
   m_m15_atr   = iATR(m_simbolo, PERIOD_M15, 14);
   m_m15_bb    = iBands(m_simbolo, PERIOD_M15, 20, 0, 2.0, PRICE_CLOSE);

   if(m_h1_ema50==INVALID_HANDLE || m_h1_ema200==INVALID_HANDLE ||
      m_m15_rsi==INVALID_HANDLE  || m_m15_macd==INVALID_HANDLE  ||
      m_m15_atr==INVALID_HANDLE  || m_m15_bb==INVALID_HANDLE)
     {
      Print("Error creando handles de indicadores.");
      return(false);
     }
   return(true);
  }

//+------------------------------------------------------------------+
void CEstrategia::Liberar(void)
  {
   IndicatorRelease(m_h1_ema50);
   IndicatorRelease(m_h1_ema200);
   IndicatorRelease(m_m15_rsi);
   IndicatorRelease(m_m15_macd);
   IndicatorRelease(m_m15_atr);
   IndicatorRelease(m_m15_bb);
  }

//+------------------------------------------------------------------+
bool CEstrategia::Buffer(int handle,int buf,int cant,double &dst[])
  {
   ArraySetAsSeries(dst, true);
   if(CopyBuffer(handle, buf, 0, cant, dst) < cant)
      return(false);
   return(true);
  }

//+------------------------------------------------------------------+
//| Estructura de mercado: "alcista", "bajista" o "rango"            |
//+------------------------------------------------------------------+
string CEstrategia::EstructuraMercado(ENUM_TIMEFRAMES tf,int velas)
  {
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(m_simbolo, tf, 0, velas, r) < velas)
      return("rango");

   double hh[], ll[];
   int    nh=0, nl=0;
   ArrayResize(hh, 8);
   ArrayResize(ll, 8);
   int v = 3;  // ventana fractal

   for(int i=v; i<velas-v && (nh<8 || nl<8); i++)
     {
      bool es_high=true, es_low=true;
      for(int k=1; k<=v; k++)
        {
         if(r[i].high < r[i-k].high || r[i].high < r[i+k].high) es_high=false;
         if(r[i].low  > r[i-k].low  || r[i].low  > r[i+k].low ) es_low=false;
        }
      if(es_high && nh<8) hh[nh++]=r[i].high;
      if(es_low  && nl<8) ll[nl++]=r[i].low;
     }
   if(nh<2 || nl<2)
      return("rango");

   // hh[0]/ll[0] son los swings mas recientes (serie temporal invertida)
   bool HH = hh[0] > hh[1];
   bool HL = ll[0] > ll[1];
   bool LH = hh[0] < hh[1];
   bool LL = ll[0] < ll[1];
   if(HH && HL) return("alcista");
   if(LH && LL) return("bajista");
   return("rango");
  }

//+------------------------------------------------------------------+
//| Order Block: ultima vela contraria antes de un impulso fuerte    |
//+------------------------------------------------------------------+
bool CEstrategia::OrderBlock(bool alcista,double &low,double &high)
  {
   int n=60;
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(m_simbolo, PERIOD_H1, 0, n, r) < n)
      return(false);

   double rango_medio=0;
   for(int i=0; i<n; i++) rango_medio += (r[i].high - r[i].low);
   rango_medio /= n;

   // Recorremos de mas antiguo a mas reciente para quedarnos con el ultimo
   for(int i=n-3; i>=2; i--)
     {
      double cuerpo_imp = MathAbs(r[i-1].close - r[i-1].open) +
                          MathAbs(r[i-2].close - r[i-2].open);
      if(alcista)
        {
         // vela bajista + impulso alcista
         if(r[i].close < r[i].open && r[i-1].close > r[i-1].open &&
            cuerpo_imp > rango_medio)
           { low=r[i].low; high=r[i].high; return(true); }
        }
      else
        {
         // vela alcista + impulso bajista
         if(r[i].close > r[i].open && r[i-1].close < r[i-1].open &&
            cuerpo_imp > rango_medio)
           { low=r[i].low; high=r[i].high; return(true); }
        }
     }
   return(false);
  }

//+------------------------------------------------------------------+
//| Fair Value Gap en H1                                             |
//+------------------------------------------------------------------+
bool CEstrategia::FairValueGap(bool alcista,double &mn,double &mx)
  {
   int n=60;
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(m_simbolo, PERIOD_H1, 0, n, r) < n)
      return(false);

   for(int i=n-2; i>=1; i--)
     {
      // r[i+1]=anterior, r[i-1]=siguiente (serie invertida)
      if(alcista && r[i-1].low > r[i+1].high)
        { mn=r[i+1].high; mx=r[i-1].low; return(true); }
      if(!alcista && r[i-1].high < r[i+1].low)
        { mn=r[i-1].high; mx=r[i+1].low; return(true); }
     }
   return(false);
  }

//+------------------------------------------------------------------+
bool CEstrategia::VelaAlcista(ENUM_TIMEFRAMES tf)
  {
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(m_simbolo, tf, 0, 3, r) < 3)
      return(false);
   double cuerpo = MathAbs(r[1].close - r[1].open);
   double rango  = r[1].high - r[1].low;
   if(rango <= 0) return(false);
   double mecha_inf = MathMin(r[1].open, r[1].close) - r[1].low;

   bool martillo = mecha_inf > cuerpo*1.8 &&
                   (r[1].high - MathMax(r[1].open,r[1].close)) < cuerpo;
   bool envolvente = (r[1].close>r[1].open && r[2].close<r[2].open &&
                      r[1].close>=r[2].open && r[1].open<=r[2].close);
   bool pinbar = (mecha_inf/rango > 0.6) && r[1].close > r[1].open;
   return(martillo || envolvente || pinbar);
  }

//+------------------------------------------------------------------+
bool CEstrategia::VelaBajista(ENUM_TIMEFRAMES tf)
  {
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(m_simbolo, tf, 0, 3, r) < 3)
      return(false);
   double cuerpo = MathAbs(r[1].close - r[1].open);
   double rango  = r[1].high - r[1].low;
   if(rango <= 0) return(false);
   double mecha_sup = r[1].high - MathMax(r[1].open, r[1].close);

   bool estrella = mecha_sup > cuerpo*1.8 &&
                   (MathMin(r[1].open,r[1].close) - r[1].low) < cuerpo;
   bool envolvente = (r[1].close<r[1].open && r[2].close>r[2].open &&
                      r[1].close<=r[2].open && r[1].open>=r[2].close);
   bool pinbar = (mecha_sup/rango > 0.6) && r[1].close < r[1].open;
   return(estrella || envolvente || pinbar);
  }

//+------------------------------------------------------------------+
bool CEstrategia::RsiSaleSobreventa(void)
  {
   double rsi[];
   if(!Buffer(m_m15_rsi, 0, 3, rsi)) return(false);
   return(rsi[2]>=30 && rsi[2]<=45 && rsi[1]>rsi[2] && rsi[1]>35);
  }

//+------------------------------------------------------------------+
bool CEstrategia::RsiSaleSobrecompra(void)
  {
   double rsi[];
   if(!Buffer(m_m15_rsi, 0, 3, rsi)) return(false);
   return(rsi[2]>=55 && rsi[2]<=70 && rsi[1]<rsi[2] && rsi[1]<65);
  }

//+------------------------------------------------------------------+
bool CEstrategia::MacdCruceAlcista(void)
  {
   double m[],s[];
   if(!Buffer(m_m15_macd, 0, 4, m)) return(false);
   if(!Buffer(m_m15_macd, 1, 4, s)) return(false);
   bool cruce = (m[2]<=s[2] && m[1]>s[1]);
   double h1=m[1]-s[1], h2=m[2]-s[2], h3=m[3]-s[3];
   bool hist = (h1>h2 && h2>h3);
   return(cruce || hist);
  }

//+------------------------------------------------------------------+
bool CEstrategia::MacdCruceBajista(void)
  {
   double m[],s[];
   if(!Buffer(m_m15_macd, 0, 4, m)) return(false);
   if(!Buffer(m_m15_macd, 1, 4, s)) return(false);
   bool cruce = (m[2]>=s[2] && m[1]<s[1]);
   double h1=m[1]-s[1], h2=m[2]-s[2], h3=m[3]-s[3];
   bool hist = (h1<h2 && h2<h3);
   return(cruce || hist);
  }

//+------------------------------------------------------------------+
bool CEstrategia::RangoLateral(void)
  {
   double up[],lo[],mid[];
   if(!Buffer(m_m15_bb, 1, 50, up)) return(false);  // banda superior
   if(!Buffer(m_m15_bb, 2, 50, lo)) return(false);  // banda inferior
   if(!Buffer(m_m15_bb, 0, 50, mid))return(false);  // base
   double ancho_actual = (up[1]-lo[1]) / mid[1];
   double suma=0;
   for(int i=1; i<50; i++) suma += (up[i]-lo[i])/mid[i];
   double ancho_medio = suma/49.0;
   return(ancho_actual < ancho_medio*0.6);
  }

//+------------------------------------------------------------------+
bool CEstrategia::AtrSuficiente(double &atr_out)
  {
   double atr[];
   if(!Buffer(m_m15_atr, 0, 21, atr)) return(false);
   double media=0;
   for(int i=1; i<=20; i++) media += atr[i];
   media /= 20.0;
   atr_out = atr[1];
   return(atr[1] >= m_atr_min && atr[1] > media);
  }

//+------------------------------------------------------------------+
//| Analisis principal con confluencia multi-timeframe               |
//+------------------------------------------------------------------+
SenalTrading CEstrategia::Analizar(void)
  {
   SenalTrading sig;
   sig.valida = false;
   sig.tipo   = -1;

   double ema50[], ema200[];
   if(!Buffer(m_h1_ema50, 0, 2, ema50))  return(sig);
   if(!Buffer(m_h1_ema200,0, 2, ema200)) return(sig);

   double precio = iClose(m_simbolo, PERIOD_H1, 0);
   if(precio<=0) return(sig);

   // Filtros generales previos
   if(RangoLateral()) return(sig);
   double atr;
   if(!AtrSuficiente(atr)) return(sig);

   string estruct_h4 = EstructuraMercado(PERIOD_H4, 80);

   double ob_l, ob_h, fvg_n, fvg_x;

   // ---------- COMPRA ----------
   bool tend_alc = (precio > ema200[0]) && (ema50[0] > ema200[0]);
   if(tend_alc && estruct_h4=="alcista")
     {
      bool en_ob  = OrderBlock(true, ob_l, ob_h) &&
                    precio>=ob_l && precio<=ob_h;
      bool en_fvg = false;
      if(!en_ob && FairValueGap(true, fvg_n, fvg_x))
         en_fvg = (precio>=fvg_n && precio<=fvg_x);

      if((en_ob || en_fvg) && RsiSaleSobreventa() && MacdCruceAlcista() &&
         (VelaAlcista(PERIOD_M5) || VelaAlcista(PERIOD_M15)))
        {
         sig.valida = true;
         sig.tipo   = ORDER_TYPE_BUY;
         sig.precio = precio;
         sig.atr    = atr;
         sig.zona_low  = en_ob ? ob_l : fvg_n;
         sig.zona_high = en_ob ? ob_h : fvg_x;
         sig.motivo = "SMC alcista: tendencia H1 + estructura H4 HH-HL + OB/FVG + RSI + MACD + vela";
         return(sig);
        }
     }

   // ---------- VENTA ----------
   bool tend_baj = (precio < ema200[0]) && (ema50[0] < ema200[0]);
   if(tend_baj && estruct_h4=="bajista")
     {
      bool en_ob  = OrderBlock(false, ob_l, ob_h) &&
                    precio>=ob_l && precio<=ob_h;
      bool en_fvg = false;
      if(!en_ob && FairValueGap(false, fvg_n, fvg_x))
         en_fvg = (precio>=fvg_n && precio<=fvg_x);

      if((en_ob || en_fvg) && RsiSaleSobrecompra() && MacdCruceBajista() &&
         (VelaBajista(PERIOD_M5) || VelaBajista(PERIOD_M15)))
        {
         sig.valida = true;
         sig.tipo   = ORDER_TYPE_SELL;
         sig.precio = precio;
         sig.atr    = atr;
         sig.zona_low  = en_ob ? ob_l : fvg_n;
         sig.zona_high = en_ob ? ob_h : fvg_x;
         sig.motivo = "SMC bajista: tendencia H1 + estructura H4 LH-LL + OB/FVG + RSI + MACD + vela";
         return(sig);
        }
     }

   return(sig);
  }

//+------------------------------------------------------------------+
//| Senal contraria fuerte para cierre anticipado                    |
//+------------------------------------------------------------------+
bool CEstrategia::SenalContrariaFuerte(int tipo_abierto)
  {
   if(tipo_abierto == ORDER_TYPE_BUY)
      return(MacdCruceBajista() && RsiSaleSobrecompra());
   if(tipo_abierto == ORDER_TYPE_SELL)
      return(MacdCruceAlcista() && RsiSaleSobreventa());
   return(false);
  }
//+------------------------------------------------------------------+
