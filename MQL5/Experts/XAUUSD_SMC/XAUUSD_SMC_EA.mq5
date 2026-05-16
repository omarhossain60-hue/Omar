//+------------------------------------------------------------------+
//|                                            XAUUSD_SMC_EA.mq5     |
//|   Expert Advisor profesional para XAUUSD (Oro/USD)               |
//|   Estrategia: Smart Money Concepts + confluencia multi-timeframe |
//|                                                                  |
//|   Instalacion:                                                   |
//|     Copia la carpeta XAUUSD_SMC dentro de MQL5/Experts/          |
//|     Compila XAUUSD_SMC_EA.mq5 en MetaEditor                       |
//|     Adjunta el EA a un grafico de XAUUSD                          |
//|     Activa "Permitir trading algoritmico"                         |
//|     Para Telegram: anade https://api.telegram.org en              |
//|       Herramientas > Opciones > Asesores Expertos > WebRequest    |
//|   Backtest: usa el Strategy Tester nativo de MetaTrader 5.        |
//+------------------------------------------------------------------+
#property copyright "XAUUSD SMC EA"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>
#include "Utilidades.mqh"
#include "Estrategia.mqh"
#include "GestionRiesgo.mqh"
#include "Notificador.mqh"
#include "FiltroNoticias.mqh"

//--- Parametros de gestion de capital
input group "=== Gestion de capital ==="
input double  InpRiesgoPct          = 5.0;        // Riesgo por operacion (% del balance)
input long    InpMagic              = 20260516;   // Numero magico
input int     InpMaxOpsDia          = 3;          // Maximo de operaciones por dia
input double  InpMargenLibreMin     = 30.0;       // Margen libre minimo (%)

//--- Filtros de entrada
input group "=== Filtros ==="
input double  InpSpreadMaxPuntos    = 35;         // Spread maximo (puntos)
input double  InpAtrMinUSD          = 0.4;        // ATR M15 minimo (USD)

//--- Horario (GMT)
input group "=== Horario (GMT) ==="
input string  InpSesion1Ini         = "08:00";    // Sesion Londres inicio
input string  InpSesion1Fin         = "12:00";    // Sesion Londres fin
input string  InpSesion2Ini         = "13:00";    // Solapamiento Londres-NY inicio
input string  InpSesion2Fin         = "17:00";    // Solapamiento Londres-NY fin
input string  InpViernesCierre      = "20:00";    // Viernes: no operar despues de
input string  InpLunesApertura      = "08:00";    // Lunes: no operar antes de

//--- Gestion de la operacion
input group "=== Gestion de la operacion ==="
input double  InpAtrMultSL          = 1.5;        // Margen SL (x ATR sobre el OB)
input double  InpTP1_RR             = 1.0;        // TP1 (multiplo de R)
input double  InpTP2_RR             = 2.0;        // TP2 (multiplo de R)
input double  InpTP3_RR             = 3.0;        // TP3 final (multiplo de R)
input double  InpTP1CierrePct       = 50;         // % a cerrar en TP1
input double  InpTP2CierrePct       = 30;         // % a cerrar en TP2
input double  InpTrailingAtrMult    = 1.0;        // Trailing tras TP2 (x ATR)

//--- Control de riesgo
input group "=== Control de riesgo ==="
input int     InpPerdidasPausa      = 2;          // Pausa tras N perdidas seguidas
input int     InpHorasPausa         = 4;          // Horas de pausa
input double  InpDDDiarioPct        = 15.0;       // Pausa diaria si cae este %
input double  InpDDTotalPct         = 25.0;       // Parada total si cae este %
input int     InpMinEntreOps        = 60;         // Minutos minimos entre operaciones

//--- Noticias
input group "=== Noticias ==="
input bool    InpFiltroNoticias     = true;       // Activar filtro de noticias
input int     InpMinAntesNoticia    = 30;         // Minutos de bloqueo antes
input int     InpMinDespuesNoticia  = 30;         // Minutos de bloqueo despues

//--- Telegram
input group "=== Telegram ==="
input string  InpTelegramToken      = "";         // Token del bot de Telegram
input string  InpTelegramChatId     = "";         // Chat ID de Telegram

//--- Objetos globales
CTrade           g_trade;
CEstrategia      g_estrategia;
CGestionRiesgo   g_riesgo;
CNotificador     g_notificador;
CFiltroNoticias  g_noticias;

string  g_simbolo;

//--- Estado de la operacion abierta
bool     g_tiene_pos      = false;
long     g_pos_id         = 0;
int      g_pos_tipo       = -1;
double   g_pos_entrada    = 0;
double   g_pos_sl         = 0;
double   g_pos_tp3        = 0;
double   g_pos_dist       = 0;
double   g_pos_atr        = 0;
double   g_pos_lote_ini   = 0;
string   g_pos_motivo     = "";
datetime g_pos_apertura   = 0;
bool     g_tp1_hecho      = false;
bool     g_tp2_hecho      = false;

//--- Metricas del dia
int      g_dia_cache      = -1;
double   g_balance_dia_ini= 0;
int      g_ops_dia        = 0;
int      g_gan_dia        = 0;
int      g_perd_dia       = 0;
double   g_pnl_dia        = 0;
int      g_reporte_dia    = -1;

//+------------------------------------------------------------------+
int OnInit()
  {
   g_simbolo = _Symbol;

   if(!SymbolSelect(g_simbolo, true))
     {
      Log("El simbolo "+g_simbolo+" no esta disponible en el broker.");
      return(INIT_FAILED);
     }
   if(StringFind(g_simbolo, "XAU") < 0)
      Log("AVISO: el simbolo "+g_simbolo+" no parece XAUUSD. Verifica el grafico.");

   g_trade.SetExpertMagicNumber((ulong)InpMagic);
   g_trade.SetTypeFillingBySymbol(g_simbolo);
   g_trade.SetDeviationInPoints(20);

   if(!g_estrategia.Inicializar(g_simbolo, InpAtrMinUSD))
      return(INIT_FAILED);

   g_riesgo.Configurar(g_simbolo, InpRiesgoPct, InpMaxOpsDia, InpMargenLibreMin,
                       InpPerdidasPausa, InpHorasPausa, InpDDDiarioPct,
                       InpDDTotalPct, InpMinEntreOps, InpAtrMultSL,
                       InpTP1_RR, InpTP2_RR, InpTP3_RR);

   g_notificador.Configurar(InpTelegramToken, InpTelegramChatId);
   g_noticias.Configurar(InpMinAntesNoticia, InpMinDespuesNoticia, InpFiltroNoticias);

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   g_riesgo.IniciarSesion(balance);
   g_balance_dia_ini = balance;
   g_dia_cache = -1;

   InicializarCSV();
   Log("EA XAUUSD SMC iniciado | Balance "+DoubleToString(balance,2));
   g_notificador.Enviar("Robot XAUUSD SMC (EA) iniciado.");

   EventSetTimer(60);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   g_estrategia.Liberar();
   Log("EA detenido. Motivo: "+IntegerToString(reason));
  }

//+------------------------------------------------------------------+
void OnTimer()
  {
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double mfree   = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double margen_libre_pct = (equity>0) ? (mfree/equity*100.0) : 100.0;

   //--- Cambio de dia GMT
   MqlDateTime st;
   TimeToStruct(TimeGMT(), st);
   int dia_id = st.year*1000 + st.day_of_year;
   g_riesgo.VerificarNuevoDia(balance);
   if(dia_id != g_dia_cache)
     {
      g_balance_dia_ini = balance;
      g_ops_dia=0; g_gan_dia=0; g_perd_dia=0; g_pnl_dia=0;
      g_dia_cache = dia_id;
     }

   MostrarEstado(balance, equity);
   EnviarReporteDiario(equity, st);

   //--- Gestion de la operacion abierta
   if(GestionarPosicion())
      return;  // hay posicion abierta y gestionada; no buscar nuevas entradas

   //--- Filtro de horario
   string motivo_h;
   if(!HorarioPermitido(st, motivo_h))
     { return; }

   //--- Filtro de noticias
   string evento;
   if(g_noticias.BloqueadoPorNoticia(evento))
     { Log("Sin operar: noticia de alto impacto ("+evento+")."); return; }

   //--- Filtro de spread
   double spread = (double)SymbolInfoInteger(g_simbolo, SYMBOL_SPREAD);
   if(spread > InpSpreadMaxPuntos)
     { return; }

   //--- Analisis de la estrategia
   SenalTrading sig = g_estrategia.Analizar();
   if(!sig.valida)
      return;

   //--- Limites de riesgo
   string motivo_r;
   if(!g_riesgo.PuedeOperar(balance, equity, margen_libre_pct, sig.tipo, motivo_r))
     { Log("Senal descartada: "+motivo_r); return; }

   //--- Niveles y lotaje
   NivelesOperacion niv = g_riesgo.CalcularNiveles(sig.tipo, sig.precio,
                                                   sig.zona_low, sig.zona_high,
                                                   sig.atr);
   double lote = g_riesgo.CalcularLote(balance, niv.distancia_sl);
   if(lote <= 0)
     { Log("Lote calculado = 0. Operacion omitida."); return; }

   AbrirOperacion(sig, niv, lote);
  }

//+------------------------------------------------------------------+
//| Abre la operacion de mercado con SL y TP final                   |
//+------------------------------------------------------------------+
void AbrirOperacion(SenalTrading &sig,NivelesOperacion &niv,double lote)
  {
   bool ok=false;
   if(sig.tipo == ORDER_TYPE_BUY)
      ok = g_trade.Buy(lote, g_simbolo, 0.0, niv.sl, niv.tp3, "XAUUSD-SMC");
   else
      ok = g_trade.Sell(lote, g_simbolo, 0.0, niv.sl, niv.tp3, "XAUUSD-SMC");

   if(!ok)
     {
      Log("Error al abrir operacion: "+IntegerToString(g_trade.ResultRetcode())+
          " "+g_trade.ResultRetcodeDescription());
      return;
     }

   string tipo_txt = (sig.tipo==ORDER_TYPE_BUY) ? "BUY" : "SELL";
   double precio_real = g_trade.ResultPrice();

   g_riesgo.RegistrarApertura(sig.tipo);

   g_tiene_pos   = true;
   g_pos_tipo    = sig.tipo;
   g_pos_entrada = (precio_real>0) ? precio_real : sig.precio;
   g_pos_sl      = niv.sl;
   g_pos_tp3     = niv.tp3;
   g_pos_dist    = niv.distancia_sl;
   g_pos_atr     = sig.atr;
   g_pos_lote_ini= lote;
   g_pos_motivo  = sig.motivo;
   g_pos_apertura= TimeGMT();
   g_tp1_hecho   = false;
   g_tp2_hecho   = false;
   g_pos_id      = ObtenerPositionId();

   Log(StringFormat("Operacion %s abierta | lote %.2f | precio %.2f | SL %.2f | TP %.2f",
                    tipo_txt, lote, g_pos_entrada, niv.sl, niv.tp3));
   g_notificador.NotificarApertura(tipo_txt, g_pos_entrada, lote,
                                   niv.sl, niv.tp3, sig.motivo);
  }

//+------------------------------------------------------------------+
//| Devuelve el position id de la posicion propia (magic+simbolo)    |
//+------------------------------------------------------------------+
long ObtenerPositionId()
  {
   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_simbolo &&
         PositionGetInteger(POSITION_MAGIC)==(long)InpMagic)
         return((long)PositionGetInteger(POSITION_IDENTIFIER));
     }
   return(0);
  }

//+------------------------------------------------------------------+
//| Selecciona la posicion propia. Devuelve true si existe.          |
//+------------------------------------------------------------------+
bool SeleccionarPosicionPropia()
  {
   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_simbolo &&
         PositionGetInteger(POSITION_MAGIC)==(long)InpMagic)
         return(true);
     }
   return(false);
  }

//+------------------------------------------------------------------+
//| Gestion de TP escalonado, break-even, trailing y senal contraria |
//| Devuelve true si hay (o habia) posicion gestionada este ciclo.   |
//+------------------------------------------------------------------+
bool GestionarPosicion()
  {
   bool existe = SeleccionarPosicionPropia();

   if(!existe)
     {
      if(g_tiene_pos)
         FinalizarOperacion("Cierre por SL/TP del broker");
      return(false);
     }

   if(!g_tiene_pos)
      return(true);  // posicion no rastreada por esta sesion

   ulong  ticket   = PositionGetInteger(POSITION_TICKET);
   double precio   = PositionGetDouble(POSITION_PRICE_CURRENT);
   double vol_act  = PositionGetDouble(POSITION_VOLUME);
   double sl_act   = PositionGetDouble(POSITION_SL);

   double tp1, tp2;
   if(g_pos_tipo == ORDER_TYPE_BUY)
     { tp1 = g_pos_entrada + g_pos_dist*InpTP1_RR;
       tp2 = g_pos_entrada + g_pos_dist*InpTP2_RR; }
   else
     { tp1 = g_pos_entrada - g_pos_dist*InpTP1_RR;
       tp2 = g_pos_entrada - g_pos_dist*InpTP2_RR; }

   bool alc_tp1 = (g_pos_tipo==ORDER_TYPE_BUY)  ? (precio>=tp1) : (precio<=tp1);
   bool alc_tp2 = (g_pos_tipo==ORDER_TYPE_BUY)  ? (precio>=tp2) : (precio<=tp2);

   //--- TP1: cerrar 50% y mover SL a break-even
   if(alc_tp1 && !g_tp1_hecho)
     {
      double vol = NormalizarVolumen(g_pos_lote_ini*InpTP1CierrePct/100.0);
      if(vol>0 && vol<vol_act)
         g_trade.PositionClosePartial(ticket, vol);
      g_trade.PositionModify(ticket, g_pos_entrada, g_pos_tp3);
      g_tp1_hecho = true;
      Log("TP1 alcanzado: 50% cerrado, SL a break-even.");
     }

   //--- TP2: cerrar 30% adicional, activar trailing
   if(alc_tp2 && !g_tp2_hecho)
     {
      double vol = NormalizarVolumen(g_pos_lote_ini*InpTP2CierrePct/100.0);
      double vcur = PositionGetDouble(POSITION_VOLUME);
      if(vol>0 && vol<vcur)
         g_trade.PositionClosePartial(ticket, vol);
      g_tp2_hecho = true;
      Log("TP2 alcanzado: 30% adicional cerrado. Trailing activado.");
     }

   //--- Trailing dinamico tras TP2
   if(g_tp2_hecho)
     {
      double margen = InpTrailingAtrMult * g_pos_atr;
      if(g_pos_tipo==ORDER_TYPE_BUY)
        {
         double nuevo = NormalizeDouble(precio-margen, 2);
         if(nuevo > sl_act)
            g_trade.PositionModify(ticket, nuevo, g_pos_tp3);
        }
      else
        {
         double nuevo = NormalizeDouble(precio+margen, 2);
         if(sl_act==0 || nuevo < sl_act)
            g_trade.PositionModify(ticket, nuevo, g_pos_tp3);
        }
     }

   //--- Cierre por senal contraria fuerte
   if(g_estrategia.SenalContrariaFuerte(g_pos_tipo))
     {
      g_trade.PositionClose(ticket);
      FinalizarOperacion("Senal contraria fuerte");
      return(true);
     }

   return(true);
  }

//+------------------------------------------------------------------+
double NormalizarVolumen(double v)
  {
   double paso = SymbolInfoDouble(g_simbolo, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(g_simbolo, SYMBOL_VOLUME_MIN);
   if(paso<=0) paso=0.01;
   v = MathFloor(v/paso)*paso;
   if(v < vmin) v = 0.0;
   return(NormalizeDouble(v,2));
  }

//+------------------------------------------------------------------+
//| Registra el cierre: P&L real desde el historial de deals         |
//+------------------------------------------------------------------+
void FinalizarOperacion(string motivo)
  {
   double pnl   = CalcularPnLCierre();
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double precio_cierre = SymbolInfoDouble(g_simbolo, SYMBOL_BID);

   g_riesgo.RegistrarCierre(pnl);

   g_ops_dia++;
   g_pnl_dia += pnl;
   if(pnl >= 0) g_gan_dia++; else g_perd_dia++;

   double win_rate = CalcularWinRate();
   string tipo_txt = (g_pos_tipo==ORDER_TYPE_BUY) ? "BUY" : "SELL";

   RegistrarOperacionCSV(tipo_txt, g_pos_entrada, g_pos_sl, g_pos_tp3,
                         g_pos_lote_ini, g_pos_motivo, precio_cierre, motivo,
                         pnl, balance, win_rate);

   g_notificador.NotificarCierre(tipo_txt, precio_cierre, pnl, motivo, balance);
   Log(StringFormat("Operacion finalizada (%s) | P&L %.2f | Balance %.2f",
                    motivo, pnl, balance));

   g_tiene_pos = false;
   g_pos_id    = 0;
  }

//+------------------------------------------------------------------+
//| Suma el profit de los deals del position id rastreado            |
//+------------------------------------------------------------------+
double CalcularPnLCierre()
  {
   double total=0;
   datetime desde = g_pos_apertura - 60;
   if(!HistorySelect(desde, TimeCurrent()))
      return(0.0);
   int n = HistoryDealsTotal();
   for(int i=0; i<n; i++)
     {
      ulong dt = HistoryDealGetTicket(i);
      if(dt==0) continue;
      if((long)HistoryDealGetInteger(dt, DEAL_POSITION_ID) != g_pos_id)
         continue;
      total += HistoryDealGetDouble(dt, DEAL_PROFIT)
             + HistoryDealGetDouble(dt, DEAL_SWAP)
             + HistoryDealGetDouble(dt, DEAL_COMMISSION);
     }
   return(total);
  }

//+------------------------------------------------------------------+
//| Reglas de horario (GMT)                                          |
//+------------------------------------------------------------------+
bool HorarioPermitido(MqlDateTime &st,string &motivo)
  {
   int dow = st.day_of_week;   // 0=Domingo ... 6=Sabado
   int mins = st.hour*60 + st.min;

   if(dow==0 || dow==6)
     { motivo="Fin de semana"; return(false); }

   if(dow==5 && mins >= HoraAMinutos(InpViernesCierre))
     { motivo="Viernes tras cierre"; return(false); }

   if(dow==1 && mins < HoraAMinutos(InpLunesApertura))
     { motivo="Lunes antes de apertura"; return(false); }

   bool s1 = (mins>=HoraAMinutos(InpSesion1Ini) && mins<=HoraAMinutos(InpSesion1Fin));
   bool s2 = (mins>=HoraAMinutos(InpSesion2Ini) && mins<=HoraAMinutos(InpSesion2Fin));
   if(s1 || s2)
     { motivo=""; return(true); }

   motivo="Fuera de sesiones de Londres / Londres-NY";
   return(false);
  }

//+------------------------------------------------------------------+
//| Monitoreo por consola/log                                        |
//+------------------------------------------------------------------+
void MostrarEstado(double balance,double equity)
  {
   double dd = 0.0;
   if(g_balance_dia_ini > 0)
      dd = MathMax(0.0, (1.0 - equity/g_balance_dia_ini)*100.0);
   double wr = CalcularWinRate();
   int abiertas = g_tiene_pos ? 1 : 0;

   string txt = StringFormat(
      "Balance %.2f | Equity %.2f | Ops %d | P&L dia %.2f | WinRate %.1f%% | DD %.2f%%",
      balance, equity, abiertas, g_pnl_dia, wr, dd);
   Comment("XAUUSD SMC EA\n", txt);
  }

//+------------------------------------------------------------------+
//| Reporte diario a las 22:00 GMT (una vez por dia)                 |
//+------------------------------------------------------------------+
void EnviarReporteDiario(double equity,MqlDateTime &st)
  {
   if(st.hour != 22)
      return;
   int dia_id = st.year*1000 + st.day_of_year;
   if(g_reporte_dia == dia_id)
      return;

   double dd = 0.0;
   if(g_balance_dia_ini > 0)
      dd = MathMax(0.0, (1.0 - equity/g_balance_dia_ini)*100.0);

   string fecha = StringFormat("%04d-%02d-%02d", st.year, st.mon, st.day);
   g_notificador.ReporteDiario(fecha, g_ops_dia, g_gan_dia, g_perd_dia,
                               g_pnl_dia, CalcularWinRate(), dd);
   g_reporte_dia = dia_id;
  }
//+------------------------------------------------------------------+
