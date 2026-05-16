//+------------------------------------------------------------------+
//|                                           FiltroNoticias.mqh     |
//|   Filtro de calendario economico usando el calendario nativo     |
//|   de MQL5. Bloquea operaciones +/- N minutos alrededor de        |
//|   eventos de alto impacto (NFP, FOMC, CPI, tipos FED/BCE).        |
//|   Nota: el calendario nativo no esta disponible en el Strategy   |
//|   Tester; en backtest este filtro se ignora automaticamente.     |
//+------------------------------------------------------------------+
#property strict

//+------------------------------------------------------------------+
class CFiltroNoticias
  {
private:
   int  m_min_antes;
   int  m_min_despues;
   bool m_activo;

public:
                     CFiltroNoticias(void){};
   void              Configurar(int min_antes,int min_despues,bool activo);
   bool              BloqueadoPorNoticia(string &evento_out);
  };

//+------------------------------------------------------------------+
void CFiltroNoticias::Configurar(int min_antes,int min_despues,bool activo)
  {
   m_min_antes   = min_antes;
   m_min_despues = min_despues;
   m_activo      = activo;
  }

//+------------------------------------------------------------------+
//| true si el momento actual cae en la ventana de un evento de      |
//| alto impacto para USD o EUR (el oro reacciona sobre todo a USD)  |
//+------------------------------------------------------------------+
bool CFiltroNoticias::BloqueadoPorNoticia(string &evento_out)
  {
   evento_out = "";
   if(!m_activo)
      return(false);

   // En el Strategy Tester el calendario no existe -> no bloquea
   if(MQLInfoInteger(MQL_TESTER))
      return(false);

   datetime ahora = TimeGMT();
   datetime desde = ahora - (datetime)(m_min_antes*60) - 3600;
   datetime hasta = ahora + (datetime)(m_min_despues*60) + 3600;

   string paises[] = {"US","EU"};
   for(int p=0; p<ArraySize(paises); p++)
     {
      MqlCalendarValue valores[];
      int n = CalendarValueHistory(valores, desde, hasta, paises[p]);
      for(int i=0; i<n; i++)
        {
         MqlCalendarEvent ev;
         if(!CalendarEventById(valores[i].event_id, ev))
            continue;
         if(ev.importance != CALENDAR_IMPORTANCE_HIGH)
            continue;

         datetime t = valores[i].time;
         datetime ini = t - (datetime)(m_min_antes*60);
         datetime fin = t + (datetime)(m_min_despues*60);
         if(ahora >= ini && ahora <= fin)
           {
            evento_out = ev.name;
            return(true);
           }
        }
     }
   return(false);
  }
//+------------------------------------------------------------------+
