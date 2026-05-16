//+------------------------------------------------------------------+
//|                                               Utilidades.mqh     |
//|   Funciones auxiliares: logging, registro CSV y manejo de tiempo |
//+------------------------------------------------------------------+
#property copyright "XAUUSD SMC EA"
#property strict

//--- Nombre del archivo de log y CSV (carpeta MQL5/Files)
#define LOG_FILE  "trading_log.txt"
#define CSV_FILE  "operaciones.csv"

//+------------------------------------------------------------------+
//| Escribe una linea con timestamp GMT en el log y en el experto    |
//+------------------------------------------------------------------+
void Log(string mensaje)
  {
   string ts = TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS);
   string linea = ts + " GMT | " + mensaje;
   Print(linea);

   int h = FileOpen(LOG_FILE, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h != INVALID_HANDLE)
     {
      FileSeek(h, 0, SEEK_END);
      FileWrite(h, linea);
      FileClose(h);
     }
  }

//+------------------------------------------------------------------+
//| Crea el CSV con cabecera si aun no existe                        |
//+------------------------------------------------------------------+
void InicializarCSV()
  {
   if(FileIsExist(CSV_FILE))
      return;
   int h = FileOpen(CSV_FILE, FILE_WRITE|FILE_CSV|FILE_ANSI, ',');
   if(h != INVALID_HANDLE)
     {
      FileWrite(h,
                "timestamp","tipo","precio_entrada","stop_loss","take_profit",
                "lotaje","motivo_entrada","precio_cierre","motivo_cierre",
                "pnl_usd","balance_final","win_rate_acumulado");
      FileClose(h);
     }
  }

//+------------------------------------------------------------------+
//| Anade una fila de operacion cerrada al CSV                       |
//+------------------------------------------------------------------+
void RegistrarOperacionCSV(string tipo,double precio_entrada,double sl,double tp,
                           double lote,string motivo_entrada,double precio_cierre,
                           string motivo_cierre,double pnl,double balance,
                           double win_rate)
  {
   InicializarCSV();
   int h = FileOpen(CSV_FILE, FILE_READ|FILE_WRITE|FILE_CSV|FILE_ANSI, ',');
   if(h == INVALID_HANDLE)
      return;
   FileSeek(h, 0, SEEK_END);
   FileWrite(h,
             TimeToString(TimeGMT(), TIME_DATE|TIME_SECONDS),
             tipo,
             DoubleToString(precio_entrada,2),
             DoubleToString(sl,2),
             DoubleToString(tp,2),
             DoubleToString(lote,2),
             motivo_entrada,
             DoubleToString(precio_cierre,2),
             motivo_cierre,
             DoubleToString(pnl,2),
             DoubleToString(balance,2),
             DoubleToString(win_rate,2));
   FileClose(h);
  }

//+------------------------------------------------------------------+
//| Calcula el win rate acumulado leyendo el CSV de operaciones      |
//+------------------------------------------------------------------+
double CalcularWinRate()
  {
   if(!FileIsExist(CSV_FILE))
      return(0.0);
   int h = FileOpen(CSV_FILE, FILE_READ|FILE_CSV|FILE_ANSI, ',');
   if(h == INVALID_HANDLE)
      return(0.0);

   int total=0, ganadoras=0, col=0;
   bool primera_fila=true;
   string celda;
   while(!FileIsEnding(h))
     {
      celda = FileReadString(h);
      // La columna 9 (indice 9) es pnl_usd
      if(col == 9 && !primera_fila)
        {
         double pnl = StringToDouble(celda);
         total++;
         if(pnl > 0)
            ganadoras++;
        }
      if(FileIsLineEnding(h))
        {
         col = 0;
         primera_fila = false;
        }
      else
         col++;
     }
   FileClose(h);
   if(total == 0)
      return(0.0);
   return(NormalizeDouble((double)ganadoras/total*100.0, 2));
  }

//+------------------------------------------------------------------+
//| Convierte "HH:MM" a minutos desde medianoche                     |
//+------------------------------------------------------------------+
int HoraAMinutos(string hhmm)
  {
   string partes[];
   if(StringSplit(hhmm, ':', partes) != 2)
      return(0);
   return((int)StringToInteger(partes[0])*60 + (int)StringToInteger(partes[1]));
  }

//+------------------------------------------------------------------+
//| Minutos desde medianoche del momento GMT indicado               |
//+------------------------------------------------------------------+
int MinutosDelDia(datetime t)
  {
   MqlDateTime st;
   TimeToStruct(t, st);
   return(st.hour*60 + st.min);
  }
//+------------------------------------------------------------------+
