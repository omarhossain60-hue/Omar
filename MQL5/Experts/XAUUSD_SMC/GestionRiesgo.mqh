//+------------------------------------------------------------------+
//|                                            GestionRiesgo.mqh     |
//|   Calculo de lotaje y control de limites de riesgo               |
//+------------------------------------------------------------------+
#property strict

//--- Niveles calculados de una operacion
struct NivelesOperacion
  {
   double sl;
   double distancia_sl;
   double tp1;
   double tp2;
   double tp3;
  };

//+------------------------------------------------------------------+
class CGestionRiesgo
  {
private:
   string   m_simbolo;
   double   m_riesgo_pct;
   int      m_max_ops_dia;
   double   m_margen_libre_min;

   int      m_perdidas_para_pausa;
   int      m_horas_pausa;
   double   m_dd_diario_pct;
   double   m_dd_total_pct;
   int      m_min_entre_ops;

   double   m_atr_mult_sl;
   double   m_tp1_rr, m_tp2_rr, m_tp3_rr;

   // Estado de sesion
   double   m_balance_inicial_total;
   double   m_balance_apertura_dia;
   int      m_dia_actual;
   int      m_ops_hoy;
   int      m_perdidas_consecutivas;
   datetime m_pausa_hasta;
   bool     m_detenido_total;
   datetime m_ultima_op_cierre;
   int      m_direcciones_hoy;   // bitmask: 1=BUY, 2=SELL

   int      DiaDelAno(datetime t);
   void     ResetDia(double balance);

public:
                     CGestionRiesgo(void){};
   void              Configurar(string simbolo,double riesgo,int max_ops,double margen_min,
                                 int perd_pausa,int horas_pausa,double dd_dia,double dd_total,
                                 int min_ops,double atr_sl,double rr1,double rr2,double rr3);
   void              IniciarSesion(double balance);
   void              VerificarNuevoDia(double balance);

   double            CalcularLote(double balance,double dist_sl);
   NivelesOperacion  CalcularNiveles(int tipo,double precio,double zona_low,
                                     double zona_high,double atr);
   bool              PuedeOperar(double balance,double equity,double margen_libre_pct,
                                 int tipo,string &motivo);
   void              RegistrarApertura(int tipo);
   void              RegistrarCierre(double pnl);

   bool              DetenidoTotal(void) { return(m_detenido_total); }
   double            BalanceAperturaDia(void) { return(m_balance_apertura_dia); }
  };

//+------------------------------------------------------------------+
void CGestionRiesgo::Configurar(string simbolo,double riesgo,int max_ops,double margen_min,
                                int perd_pausa,int horas_pausa,double dd_dia,double dd_total,
                                int min_ops,double atr_sl,double rr1,double rr2,double rr3)
  {
   m_simbolo             = simbolo;
   m_riesgo_pct          = riesgo;
   m_max_ops_dia         = max_ops;
   m_margen_libre_min    = margen_min;
   m_perdidas_para_pausa = perd_pausa;
   m_horas_pausa         = horas_pausa;
   m_dd_diario_pct       = dd_dia;
   m_dd_total_pct        = dd_total;
   m_min_entre_ops       = min_ops;
   m_atr_mult_sl         = atr_sl;
   m_tp1_rr              = rr1;
   m_tp2_rr              = rr2;
   m_tp3_rr              = rr3;

   m_detenido_total      = false;
   m_pausa_hasta         = 0;
   m_ultima_op_cierre    = 0;
   m_perdidas_consecutivas = 0;
  }

//+------------------------------------------------------------------+
int CGestionRiesgo::DiaDelAno(datetime t)
  {
   MqlDateTime st;
   TimeToStruct(t, st);
   return(st.year*1000 + st.day_of_year);
  }

//+------------------------------------------------------------------+
void CGestionRiesgo::ResetDia(double balance)
  {
   m_dia_actual           = DiaDelAno(TimeGMT());
   m_balance_apertura_dia = balance;
   m_ops_hoy              = 0;
   m_direcciones_hoy      = 0;
  }

//+------------------------------------------------------------------+
void CGestionRiesgo::IniciarSesion(double balance)
  {
   m_balance_inicial_total = balance;
   ResetDia(balance);
  }

//+------------------------------------------------------------------+
void CGestionRiesgo::VerificarNuevoDia(double balance)
  {
   if(m_dia_actual != DiaDelAno(TimeGMT()))
      ResetDia(balance);
  }

//+------------------------------------------------------------------+
//| Lote arriesgando 'riesgo_pct' % del balance                      |
//+------------------------------------------------------------------+
double CGestionRiesgo::CalcularLote(double balance,double dist_sl)
  {
   if(dist_sl <= 0) return(0.0);

   double riesgo_usd = balance * (m_riesgo_pct/100.0);
   double tick_val   = SymbolInfoDouble(m_simbolo, SYMBOL_TRADE_TICK_VALUE);
   double tick_size  = SymbolInfoDouble(m_simbolo, SYMBOL_TRADE_TICK_SIZE);
   if(tick_size <= 0) tick_size = SymbolInfoDouble(m_simbolo, SYMBOL_POINT);

   double perdida_por_lote = (dist_sl / tick_size) * tick_val;
   if(perdida_por_lote <= 0) return(0.0);

   double lote = riesgo_usd / perdida_por_lote;

   double paso = SymbolInfoDouble(m_simbolo, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(m_simbolo, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(m_simbolo, SYMBOL_VOLUME_MAX);
   if(paso <= 0) paso = 0.01;

   lote = MathFloor(lote/paso)*paso;
   lote = MathMax(vmin, MathMin(lote, vmax));
   return(NormalizeDouble(lote, 2));
  }

//+------------------------------------------------------------------+
//| SL al otro lado del OB + 1.5xATR ; TP escalonado 1R/2R/3R        |
//+------------------------------------------------------------------+
NivelesOperacion CGestionRiesgo::CalcularNiveles(int tipo,double precio,
                                                 double zona_low,double zona_high,
                                                 double atr)
  {
   NivelesOperacion n;
   double margen = m_atr_mult_sl * atr;
   double dist;

   if(tipo == ORDER_TYPE_BUY)
     {
      double base = (zona_low>0) ? zona_low : precio-atr;
      n.sl  = base - margen;
      dist  = precio - n.sl;
      n.tp1 = precio + dist*m_tp1_rr;
      n.tp2 = precio + dist*m_tp2_rr;
      n.tp3 = precio + dist*m_tp3_rr;
     }
   else
     {
      double base = (zona_high>0) ? zona_high : precio+atr;
      n.sl  = base + margen;
      dist  = n.sl - precio;
      n.tp1 = precio - dist*m_tp1_rr;
      n.tp2 = precio - dist*m_tp2_rr;
      n.tp3 = precio - dist*m_tp3_rr;
     }

   n.distancia_sl = MathAbs(dist);
   n.sl  = NormalizeDouble(n.sl, 2);
   n.tp1 = NormalizeDouble(n.tp1, 2);
   n.tp2 = NormalizeDouble(n.tp2, 2);
   n.tp3 = NormalizeDouble(n.tp3, 2);
   return(n);
  }

//+------------------------------------------------------------------+
//| Comprueba todos los limites de riesgo                            |
//+------------------------------------------------------------------+
bool CGestionRiesgo::PuedeOperar(double balance,double equity,double margen_libre_pct,
                                 int tipo,string &motivo)
  {
   if(m_detenido_total)
     { motivo="Robot detenido por drawdown total."; return(false); }

   if(m_balance_inicial_total > 0)
     {
      double dd_total = (1.0 - equity/m_balance_inicial_total)*100.0;
      if(dd_total >= m_dd_total_pct)
        {
         m_detenido_total = true;
         motivo = StringFormat("PARADA TOTAL: drawdown %.2f%%", dd_total);
         return(false);
        }
     }

   if(m_balance_apertura_dia > 0)
     {
      double dd_dia = (1.0 - equity/m_balance_apertura_dia)*100.0;
      if(dd_dia >= m_dd_diario_pct)
        { motivo=StringFormat("Drawdown diario %.2f%% alcanzado.",dd_dia); return(false); }
     }

   if(m_pausa_hasta > 0 && TimeGMT() < m_pausa_hasta)
     { motivo="En pausa por perdidas consecutivas."; return(false); }

   if(m_ops_hoy >= m_max_ops_dia)
     { motivo=StringFormat("Maximo %d operaciones diarias.",m_max_ops_dia); return(false); }

   int bit = (tipo==ORDER_TYPE_BUY) ? 1 : 2;
   if((m_direcciones_hoy & bit) != 0)
     { motivo="Ya se opero en esa direccion hoy."; return(false); }

   if(m_ultima_op_cierre > 0)
     {
      int transc = (int)((TimeGMT()-m_ultima_op_cierre)/60);
      if(transc < m_min_entre_ops)
        { motivo=StringFormat("Esperar %d min entre operaciones.",m_min_entre_ops-transc); return(false); }
     }

   if(margen_libre_pct < m_margen_libre_min)
     { motivo=StringFormat("Margen libre %.1f%% insuficiente.",margen_libre_pct); return(false); }

   motivo="";
   return(true);
  }

//+------------------------------------------------------------------+
void CGestionRiesgo::RegistrarApertura(int tipo)
  {
   m_ops_hoy++;
   m_direcciones_hoy |= (tipo==ORDER_TYPE_BUY) ? 1 : 2;
  }

//+------------------------------------------------------------------+
void CGestionRiesgo::RegistrarCierre(double pnl)
  {
   m_ultima_op_cierre = TimeGMT();
   if(pnl < 0)
     {
      m_perdidas_consecutivas++;
      if(m_perdidas_consecutivas >= m_perdidas_para_pausa)
        {
         m_pausa_hasta = TimeGMT() + m_horas_pausa*3600;
         m_perdidas_consecutivas = 0;
        }
     }
   else
      m_perdidas_consecutivas = 0;
  }
//+------------------------------------------------------------------+
