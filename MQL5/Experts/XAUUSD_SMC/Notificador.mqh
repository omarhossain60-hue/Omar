//+------------------------------------------------------------------+
//|                                             Notificador.mqh      |
//|   Notificaciones por Telegram via WebRequest                     |
//|   Requiere anadir https://api.telegram.org en                    |
//|   Herramientas > Opciones > Asesores Expertos > WebRequest       |
//+------------------------------------------------------------------+
#property strict

//+------------------------------------------------------------------+
class CNotificador
  {
private:
   string m_token;
   string m_chat;
   bool   m_activo;

   string UrlEncode(string texto);

public:
                     CNotificador(void){};
   void              Configurar(string token,string chat);
   void              Enviar(string mensaje);
   void              NotificarApertura(string tipo,double precio,double lote,
                                       double sl,double tp,string motivo);
   void              NotificarCierre(string tipo,double precio_cierre,double pnl,
                                     string motivo,double balance);
   void              ReporteDiario(string fecha,int total,int gan,int perd,
                                   double pnl,double win_rate,double dd);
  };

//+------------------------------------------------------------------+
void CNotificador::Configurar(string token,string chat)
  {
   m_token  = token;
   m_chat   = chat;
   m_activo = (StringLen(token)>0 && StringLen(chat)>0);
   if(!m_activo)
      Print("Telegram no configurado: notificaciones desactivadas.");
  }

//+------------------------------------------------------------------+
string CNotificador::UrlEncode(string texto)
  {
   string out="";
   uchar bytes[];
   int n = StringToCharArray(texto, bytes, 0, -1, CP_UTF8) - 1;
   for(int i=0; i<n; i++)
     {
      uchar c = bytes[i];
      if((c>='0'&&c<='9')||(c>='A'&&c<='Z')||(c>='a'&&c<='z')||
         c=='-'||c=='_'||c=='.'||c=='~')
         out += CharToString(c);
      else
         out += StringFormat("%%%02X", c);
     }
   return(out);
  }

//+------------------------------------------------------------------+
void CNotificador::Enviar(string mensaje)
  {
   if(!m_activo) return;

   string url = "https://api.telegram.org/bot"+m_token+"/sendMessage";
   string params = "chat_id="+m_chat+"&text="+UrlEncode(mensaje);

   char post[], result[];
   string result_headers;
   int len = StringToCharArray(params, post, 0, -1, CP_UTF8) - 1;
   ArrayResize(post, len);

   ResetLastError();
   int code = WebRequest("POST", url,
                         "Content-Type: application/x-www-form-urlencoded\r\n",
                         5000, post, result, result_headers);
   if(code == -1)
      Print("Error WebRequest Telegram: ", GetLastError(),
            " (anade la URL en Opciones > Asesores Expertos).");
   else if(code != 200)
      Print("Telegram respondio HTTP ", code);
  }

//+------------------------------------------------------------------+
void CNotificador::NotificarApertura(string tipo,double precio,double lote,
                                     double sl,double tp,string motivo)
  {
   Enviar(StringFormat("OPERACION ABIERTA\nTipo: %s\nPrecio: %.2f\nLote: %.2f\n"
                       "SL: %.2f\nTP final: %.2f\nMotivo: %s",
                       tipo, precio, lote, sl, tp, motivo));
  }

//+------------------------------------------------------------------+
void CNotificador::NotificarCierre(string tipo,double precio_cierre,double pnl,
                                   string motivo,double balance)
  {
   string r = (pnl>=0) ? "[GANADA]" : "[PERDIDA]";
   Enviar(StringFormat("OPERACION CERRADA %s\nTipo: %s\nPrecio cierre: %.2f\n"
                       "P&L: %.2f USD\nMotivo: %s\nBalance: %.2f USD",
                       r, tipo, precio_cierre, pnl, motivo, balance));
  }

//+------------------------------------------------------------------+
void CNotificador::ReporteDiario(string fecha,int total,int gan,int perd,
                                 double pnl,double win_rate,double dd)
  {
   Enviar(StringFormat("REPORTE DIARIO (%s)\nOperaciones: %d\nGanadoras: %d\n"
                       "Perdedoras: %d\nP&L del dia: %.2f USD\nWin rate: %.2f%%\n"
                       "Drawdown: %.2f%%",
                       fecha, total, gan, perd, pnl, win_rate, dd));
  }
//+------------------------------------------------------------------+
