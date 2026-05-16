# Robot de Trading XAUUSD — Smart Money Concepts

Robot de trading profesional y modular para **XAUUSD (Oro/USD)** sobre
**MetaTrader 5**, basado en **Smart Money Concepts (SMC)** con confluencia
multi-timeframe (H4 / H1 / M15 / M5), gestión de capital dinámica, filtro
de noticias económicas, control de riesgo, notificaciones por Telegram y
motor de backtesting.

> ⚠️ **Aviso de riesgo**: operar con apalancamiento conlleva un riesgo alto
> de pérdida de capital. El riesgo por defecto del 10% por operación es
> agresivo. Prueba siempre en cuenta **demo** y ajusta `porcentaje_riesgo`
> antes de operar en real. Este software se entrega sin garantías.

---

> 🟢 **¿Quieres un Expert Advisor nativo de MT5?** Ve directamente a la
> sección [**Expert Advisor MQL5**](#expert-advisor-mql5-recomendado-para-mt5).
> La versión Python documentada debajo es una alternativa que se conecta a
> MT5 desde fuera, no un EA.

---

## Expert Advisor MQL5 (recomendado para MT5)

EA nativo escrito en MQL5 que corre **dentro** del terminal MetaTrader 5,
adjunto a un gráfico de XAUUSD. No requiere Python ni procesos externos y
se puede backtestear con el **Strategy Tester** nativo de MT5.

### Estructura (`MQL5/Experts/XAUUSD_SMC/`)

```
XAUUSD_SMC_EA.mq5     EA principal: inputs, OnInit/OnTimer, ejecución
Estrategia.mqh        Análisis SMC multi-timeframe y señales
GestionRiesgo.mqh     Lotaje, niveles SL/TP y límites de riesgo
Notificador.mqh       Notificaciones Telegram (WebRequest)
FiltroNoticias.mqh    Calendario económico nativo de MQL5
Utilidades.mqh        Logging, registro CSV y manejo de tiempo
```

### Instalación del EA

1. Abre MetaTrader 5 → `Archivo → Abrir carpeta de datos`.
2. Copia la carpeta `MQL5/Experts/XAUUSD_SMC` dentro de `MQL5/Experts/`
   de esa carpeta de datos.
3. Abre **MetaEditor**, abre `XAUUSD_SMC_EA.mq5` y pulsa **Compilar** (F7).
   Debe compilar sin errores (los `.mqh` se incluyen automáticamente).
4. En MT5, abre un gráfico de **XAUUSD** y arrastra el EA desde el
   *Navegador → Asesores Expertos*.
5. En el diálogo del EA marca **"Permitir trading algorítmico"** y revisa
   los parámetros de entrada.
6. Activa el botón global **"Trading algorítmico"** de la barra superior.

### Telegram en el EA

`Herramientas → Opciones → Asesores Expertos`, marca **"Permitir
WebRequest para las URL listadas"** y añade:

```
https://api.telegram.org
```

Luego rellena los inputs `InpTelegramToken` e `InpTelegramChatId`. Si los
dejas vacíos, el EA opera igual pero sin notificaciones.

### Parámetros (inputs) del EA

Todos configurables al adjuntar el EA o en el Strategy Tester:

| Grupo | Inputs principales |
|-------|--------------------|
| Gestión de capital | `InpRiesgoPct` (5% por defecto), `InpMagic`, `InpMaxOpsDia`, `InpMargenLibreMin` |
| Filtros | `InpSpreadMaxPuntos`, `InpAtrMinUSD` |
| Horario (GMT) | sesiones Londres / Londres-NY, viernes cierre, lunes apertura |
| Gestión de la operación | `InpAtrMultSL`, `InpTP1/2/3_RR`, `% cierre`, trailing |
| Control de riesgo | pausa por pérdidas, DD diario/total, min. entre operaciones |
| Noticias | `InpFiltroNoticias`, minutos antes/después |
| Telegram | token y chat id |

### Backtest del EA

Usa el **Strategy Tester** de MT5 (`Ver → Probador de estrategias`):
selecciona `XAUUSD_SMC_EA`, símbolo `XAUUSD`, modelo *"Cada tick basado en
ticks reales"*, ≥ 2 años de histórico y ejecuta. El propio probador genera
las métricas (beneficio, profit factor, drawdown, Sharpe, etc.) y la curva
de balance.

> Nota: el calendario económico nativo de MQL5 **no** está disponible en el
> Strategy Tester; el filtro de noticias se desactiva automáticamente
> durante el backtest.

### Archivos generados por el EA

En `MQL5/Files/`: `trading_log.txt` y `operaciones.csv`.

---

## Versión Python (alternativa, conexión externa a MT5)

## Arquitectura

```
main.py          Loop principal del robot y orquestación
broker.py        Conexión y operaciones con MetaTrader 5
strategy.py      Análisis SMC y generación de señales
risk_manager.py  Cálculo de lotaje y límites de riesgo
notifier.py      Notificaciones por Telegram
news_filter.py   Filtro de calendario económico (Forex Factory)
backtest.py      Motor de backtesting + reporte/gráfica
utils.py         Configuración, logging y registro CSV
config.json      Configuración del robot
```

---

## 1. Instalación

Requiere **Python 3.10+** y un terminal **MetaTrader 5** instalado
(la librería oficial sólo funciona en Windows).

```bash
git clone <repo>
cd Omar
python -m venv venv
# Windows:
venv\Scripts\activate
# Linux/Mac (solo para backtest sin MT5 / desarrollo):
source venv/bin/activate

pip install -r requirements.txt
```

---

## 2. Configuración de MetaTrader 5

1. Instala el terminal **MetaTrader 5** de tu broker.
2. Abre una cuenta **demo** o **real** que ofrezca el símbolo `XAUUSD`
   (algunos brokers lo llaman `GOLD` o `XAUUSDm`; ajusta `simbolo`).
3. En el terminal: `Herramientas → Opciones → Asesores Expertos` y activa
   **"Permitir trading algorítmico"**.
4. Rellena la sección `mt5` de `config.json`:

```json
"mt5": {
    "login": 12345678,
    "password": "tu_password",
    "server": "NombreBroker-Demo",
    "path": "C:\\Program Files\\MetaTrader 5\\terminal64.exe"
}
```

Si dejas `login` en `0`, se usará la cuenta ya conectada en el terminal
abierto.

> Para no subir credenciales al repositorio, copia `config.json` a
> `config.local.json` y pon ahí tus datos. El robot prioriza
> `config.local.json` y `.gitignore` lo excluye del control de versiones.

---

## 3. Configuración del bot de Telegram

1. Habla con [@BotFather](https://t.me/BotFather) en Telegram y crea un bot
   con `/newbot`. Copia el **token**.
2. Escribe un mensaje a tu nuevo bot.
3. Obtén tu `chat_id` visitando:
   `https://api.telegram.org/bot<TOKEN>/getUpdates` y busca `"chat":{"id":...}`.
4. Rellena en `config.json`:

```json
"telegram": {
    "token_telegram": "123456:ABC-DEF...",
    "chat_id": "987654321"
}
```

Si lo dejas vacío, el robot funciona igual pero sin notificaciones.

---

## 4. Parámetros principales (`config.json`)

| Clave | Descripción | Defecto |
|-------|-------------|---------|
| `modo` | `real`, `demo` o `backtest` | `demo` |
| `trading.simbolo` | Símbolo del oro en tu broker | `XAUUSD` |
| `trading.porcentaje_riesgo` | % del balance arriesgado por operación | `5` |
| `trading.max_operaciones_dia` | Máximo de operaciones diarias | `3` |
| `horario.sesiones_gmt` | Ventanas de trading (Londres / Londres-NY) | 08-12 / 13-17 |
| `riesgo.drawdown_diario_pct` | Pausa el día si cae este % | `15` |
| `riesgo.drawdown_total_pct` | Parada total si cae este % | `25` |
| `gestion_operacion` | TP escalonado, break-even, trailing | 1R/2R/3R |

---

## 5. Ejecutar el backtest

1. Pon `"modo": "backtest"` en `config.json`.
2. Ajusta `backtest.anos_historico` (mínimo 2) y `balance_inicial`.
3. Asegúrate de tener el terminal MT5 abierto (la descarga del histórico
   se hace vía MT5).
4. Ejecuta:

```bash
python main.py
```

Se genera un reporte por consola/log con **total de operaciones, win rate,
profit factor, max drawdown, sharpe ratio y beneficio total**, y una
gráfica de la evolución del balance en `reportes/backtest_balance_*.png`.

---

## 6. Ejecutar en DEMO

1. Configura una cuenta demo en la sección `mt5`.
2. Pon `"modo": "demo"`.
3. Lanza:

```bash
python main.py
```

El robot evalúa el mercado cada 60 s, respeta el horario de sesiones,
filtra noticias de alto impacto y opera según la estrategia SMC.
Detén con `Ctrl + C`.

---

## 7. Ejecutar en REAL

> Hazlo sólo tras validar resultados en demo y backtest, y reduciendo
> `porcentaje_riesgo` a un valor prudente (1–2%).

1. Configura la cuenta real en `mt5`.
2. Pon `"modo": "real"`.
3. Ejecuta `python main.py`.

Recomendado: ejecutarlo en un VPS Windows 24/5 para no perder operaciones.

---

## 8. Estrategia (resumen)

- **Tendencia (H4/H1)**: estructura de mercado (HH-HL / LH-LL), EMA50/EMA200,
  Order Blocks y Fair Value Gaps en H1.
- **Entrada (M15/M5)**: retroceso a OB/FVG + RSI saliendo de zona +
  cruce/histograma MACD + vela de confirmación + ATR > media.
- **Filtros anti-falsas señales**: spread, ATR mínimo, tiempo entre
  operaciones, no repetir dirección el mismo día, rango lateral (Bollinger).
- **Gestión**: SL al otro lado del OB + 1.5×ATR; TP escalonado 1R/2R/3R
  (50%/30%/20%); break-even en TP1; trailing 1×ATR tras TP2; cierre por
  señal contraria fuerte.
- **Seguridad**: máx. 3 ops/día, pausa 4 h tras 2 pérdidas seguidas,
  pausa diaria al -15%, parada total al -25%.

---

## 9. Archivos generados

- `trading_log.txt` — log detallado con timestamp GMT.
- `operaciones.csv` — registro completo de cada operación cerrada.
- `reportes/*.png` — gráficas del backtest.

Ninguno se sube al repositorio (`.gitignore`).

---

## 10. Notas y limitaciones

- La librería `MetaTrader5` sólo funciona en **Windows**. En Linux/Mac
  puedes desarrollar pero no conectar a MT5.
- El calendario económico usa el feed semanal público de Forex Factory;
  si la URL cambia, ajusta `FF_URL` en `news_filter.py`.
- En backtest, M5 se aproxima con M15 y los timeframes superiores se
  reconstruyen por *resample*; los resultados son orientativos, no una
  garantía de rendimiento futuro.
