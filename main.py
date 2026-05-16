"""
main.py
Loop principal del robot de trading XAUUSD (Smart Money Concepts).

Modos (config.json -> "modo"):
  - "real"  : opera con cuenta real de MT5
  - "demo"  : opera con cuenta demo de MT5
  - "backtest": ejecuta el motor de backtesting y termina

Uso:
  python main.py
"""

import sys
import time
import traceback
from datetime import datetime

from utils import (
    cargar_config, configurar_logger, ahora_gmt, en_rango_horario,
    parse_hora, registrar_operacion_csv, calcular_win_rate, inicializar_csv,
)
from broker import Broker
from strategy import Estrategia
from risk_manager import RiskManager
from notifier import Notifier
from news_filter import NewsFilter
from backtest import Backtester

INTERVALO_LOOP_SEG = 60  # frecuencia de evaluacion del mercado


# ---------------------------------------------------------------------- #
# Filtro de horario de operaciones
# ---------------------------------------------------------------------- #
def horario_permitido(config, logger):
    """
    Aplica las reglas de horario:
      - No sabados ni domingos
      - No viernes despues de las 20:00 GMT
      - No lunes antes de las 08:00 GMT
      - Solo sesiones Londres / solapamiento Londres-NY
    """
    h = config["horario"]
    ahora = ahora_gmt()
    dia = ahora.weekday()  # 0=lunes ... 6=domingo

    if dia >= 5:
        return False, "Fin de semana (sin operaciones)."

    if dia == 4 and ahora.time() >= parse_hora(h["viernes_cierre_gmt"]):
        return False, "Viernes tras cierre (riesgo de gap)."

    if dia == 0 and ahora.time() < parse_hora(h["lunes_apertura_gmt"]):
        return False, "Lunes antes de apertura."

    for inicio, fin in h["sesiones_gmt"]:
        if en_rango_horario(ahora, inicio, fin):
            return True, ""

    return False, "Fuera de sesiones de Londres / Londres-NY."


# ---------------------------------------------------------------------- #
# Estado del robot en ejecucion
# ---------------------------------------------------------------------- #
class RobotEstado:
    """Mantiene el estado de la operacion abierta y metricas del dia."""

    def __init__(self):
        self.posicion_meta = None       # metadatos de la operacion abierta
        self.reporte_enviado_dia = None
        self.ops_dia = []               # lista de pnl del dia
        self.balance_dia_inicio = None


# ---------------------------------------------------------------------- #
# Gestion de la operacion abierta (TP escalonado / BE / trailing)
# ---------------------------------------------------------------------- #
def gestionar_operacion(broker, estado, config, logger, notifier, risk):
    """Aplica TP escalonado, break-even, trailing y cierre por senal contraria."""
    posiciones = broker.posiciones_abiertas()
    meta = estado.posicion_meta

    if not posiciones:
        if meta is not None:
            # La posicion se cerro (SL/TP alcanzado por el broker)
            _finalizar_operacion(broker, estado, logger, notifier, risk, "Cierre por broker")
        return

    pos = posiciones[0]
    if meta is None:
        return  # operacion no gestionada por este robot en esta sesion

    g = config["gestion_operacion"]
    tipo = meta["tipo"]
    dist = meta["distancia_sl"]
    entrada = meta["precio_entrada"]
    atr = meta["atr"]
    precio_actual = pos.price_current

    # --- TP escalonado ---
    if tipo == "BUY":
        tp1 = entrada + dist * g["tp1_rr"]
        tp2 = entrada + dist * g["tp2_rr"]
    else:
        tp1 = entrada - dist * g["tp1_rr"]
        tp2 = entrada - dist * g["tp2_rr"]

    alcanzo_tp1 = (tipo == "BUY" and precio_actual >= tp1) or \
                  (tipo == "SELL" and precio_actual <= tp1)
    alcanzo_tp2 = (tipo == "BUY" and precio_actual >= tp2) or \
                  (tipo == "SELL" and precio_actual <= tp2)

    if alcanzo_tp1 and not meta.get("tp1_hecho"):
        vol = round(meta["lote_inicial"] * g["tp1_cierre_pct"] / 100, 2)
        broker.cerrar_parcial(pos, vol)
        broker.modificar_sl_tp(pos, sl=entrada)  # break-even
        meta["tp1_hecho"] = True
        logger.info("TP1 alcanzado: 50% cerrado y SL a break-even.")

    if alcanzo_tp2 and not meta.get("tp2_hecho"):
        vol = round(meta["lote_inicial"] * g["tp2_cierre_pct"] / 100, 2)
        broker.cerrar_parcial(pos, vol)
        meta["tp2_hecho"] = True
        logger.info("TP2 alcanzado: 30% adicional cerrado. Activado trailing.")

    # --- Trailing stop dinamico tras TP2 ---
    if meta.get("tp2_hecho"):
        margen = g["trailing_atr_mult"] * atr
        if tipo == "BUY":
            nuevo_sl = precio_actual - margen
            if nuevo_sl > pos.sl:
                broker.modificar_sl_tp(pos, sl=nuevo_sl)
        else:
            nuevo_sl = precio_actual + margen
            if nuevo_sl < pos.sl or pos.sl == 0:
                broker.modificar_sl_tp(pos, sl=nuevo_sl)

    # --- Cierre por senal contraria fuerte ---
    estrategia = estado._estrategia
    velas = _descargar_timeframes(broker)
    if velas and estrategia.senal_contraria_fuerte(velas, tipo):
        broker.cerrar_total(pos, "Senal contraria fuerte")
        _finalizar_operacion(broker, estado, logger, notifier, risk,
                             "Senal contraria fuerte")


def _finalizar_operacion(broker, estado, logger, notifier, risk, motivo):
    """Registra el cierre de la operacion en CSV y actualiza estado/riesgo."""
    meta = estado.posicion_meta
    if meta is None:
        return

    info = broker.info_cuenta()
    balance = info["balance"] if info else 0.0

    # Estimar PnL a partir del historico de deals recientes del ticket
    pnl = _calcular_pnl_cierre(broker, meta)
    estado.ops_dia.append(pnl)
    risk.registrar_cierre(pnl)

    win_rate = calcular_win_rate()
    registrar_operacion_csv({
        "timestamp": ahora_gmt().strftime("%Y-%m-%d %H:%M:%S"),
        "tipo": meta["tipo"],
        "precio_entrada": meta["precio_entrada"],
        "stop_loss": meta["sl"],
        "take_profit": meta["tp3"],
        "lotaje": meta["lote_inicial"],
        "motivo_entrada": meta["motivo"],
        "precio_cierre": meta.get("precio_cierre", ""),
        "motivo_cierre": motivo,
        "pnl_usd": round(pnl, 2),
        "balance_final": round(balance, 2),
        "win_rate_acumulado": win_rate,
    })
    notifier.notificar_cierre(meta["tipo"], meta.get("precio_cierre", 0.0),
                              pnl, motivo, balance)
    logger.info(f"Operacion finalizada ({motivo}) | P&L {pnl:.2f} | Balance {balance:.2f}")
    estado.posicion_meta = None


def _calcular_pnl_cierre(broker, meta):
    """Obtiene el P&L real consultando el historial de deals del ticket."""
    try:
        import MetaTrader5 as mt5
        desde = meta["hora_apertura"]
        deals = mt5.history_deals_get(desde, datetime.now())
        if deals:
            relacionados = [d for d in deals if d.magic == broker.magic]
            return sum(d.profit for d in relacionados[-4:])
    except Exception:
        pass
    return 0.0


# ---------------------------------------------------------------------- #
# Descarga de timeframes
# ---------------------------------------------------------------------- #
def _descargar_timeframes(broker):
    """Descarga las velas de los 4 timeframes necesarios."""
    h4 = broker.obtener_velas("H4", 300)
    h1 = broker.obtener_velas("H1", 400)
    m15 = broker.obtener_velas("M15", 300)
    m5 = broker.obtener_velas("M5", 300)
    if any(x is None for x in (h4, h1, m15, m5)):
        return None
    return {"H4": h4, "H1": h1, "M15": m15, "M5": m5}


# ---------------------------------------------------------------------- #
# Monitoreo por consola
# ---------------------------------------------------------------------- #
def imprimir_estado(info, estado, logger):
    """Muestra balance, equity, P&L diario, win rate y drawdown."""
    pnl_dia = sum(estado.ops_dia)
    win_rate = calcular_win_rate()
    dd = 0.0
    if estado.balance_dia_inicio:
        dd = max(0.0, (1 - info["equity"] / estado.balance_dia_inicio) * 100)
    logger.info(
        f"[ESTADO] Balance {info['balance']:.2f} | Equity {info['equity']:.2f} | "
        f"Ops abiertas {0 if estado.posicion_meta is None else 1} | "
        f"P&L dia {pnl_dia:.2f} | WinRate {win_rate:.1f}% | DD {dd:.2f}%"
    )


# ---------------------------------------------------------------------- #
# Reporte diario
# ---------------------------------------------------------------------- #
def enviar_reporte_diario(estado, notifier, info):
    """Envia el reporte diario a las 22:00 GMT (una vez por dia)."""
    ahora = ahora_gmt()
    if ahora.hour != 22:
        return
    hoy = ahora.date()
    if estado.reporte_enviado_dia == hoy:
        return

    pnls = estado.ops_dia
    ganadoras = len([p for p in pnls if p > 0])
    perdedoras = len([p for p in pnls if p < 0])
    dd = 0.0
    if estado.balance_dia_inicio:
        dd = max(0.0, (1 - info["equity"] / estado.balance_dia_inicio) * 100)

    notifier.reporte_diario({
        "fecha": hoy.isoformat(),
        "total": len(pnls),
        "ganadoras": ganadoras,
        "perdedoras": perdedoras,
        "pnl": sum(pnls),
        "win_rate": calcular_win_rate(),
        "drawdown": dd,
    })
    estado.reporte_enviado_dia = hoy
    estado.ops_dia = []


# ---------------------------------------------------------------------- #
# Loop principal de trading
# ---------------------------------------------------------------------- #
def loop_trading(config, logger):
    broker = Broker(config, logger)
    if not broker.conectar():
        logger.error("No se pudo conectar al broker. Abortando.")
        return

    estrategia = Estrategia(config, logger)
    risk = RiskManager(config, logger)
    notifier = Notifier(config, logger)
    news = NewsFilter(config, logger)

    estado = RobotEstado()
    estado._estrategia = estrategia

    info = broker.info_cuenta()
    risk.iniciar_sesion(info["balance"])
    estado.balance_dia_inicio = info["balance"]
    inicializar_csv()
    notifier.enviar("🤖 Robot XAUUSD SMC iniciado.")
    logger.info("Robot iniciado. Entrando al loop principal.")

    while True:
        try:
            if not broker.asegurar_conexion():
                time.sleep(30)
                continue

            info = broker.info_cuenta()
            if info is None:
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            risk.verificar_nuevo_dia(info["balance"])
            if risk.dia_actual != getattr(estado, "_dia_cache", None):
                estado.balance_dia_inicio = info["balance"]
                estado._dia_cache = risk.dia_actual

            imprimir_estado(info, estado, logger)
            enviar_reporte_diario(estado, notifier, info)

            # Gestionar operacion abierta
            gestionar_operacion(broker, estado, config, logger, notifier, risk)
            if estado.posicion_meta is not None:
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Filtro de horario
            ok_horario, motivo_h = horario_permitido(config, logger)
            if not ok_horario:
                logger.info(f"Sin operar: {motivo_h}")
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Filtro de noticias
            bloqueado, evento = news.bloqueado_por_noticia()
            if bloqueado:
                logger.info(f"Sin operar: noticia de alto impacto ({evento}).")
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Filtro de spread
            spread = broker.spread_actual_puntos()
            if spread is not None and spread > config["trading"]["spread_maximo_puntos"]:
                logger.info(f"Sin operar: spread {spread:.0f} pts demasiado alto.")
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Analisis de la estrategia
            velas = _descargar_timeframes(broker)
            if velas is None:
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            senal = estrategia.analizar(velas)
            if senal is None:
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Comprobar limites de riesgo
            puede, motivo_r = risk.puede_operar(info, senal["tipo"])
            if not puede:
                logger.info(f"Senal {senal['tipo']} descartada: {motivo_r}")
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Calcular niveles y lotaje
            niveles = risk.calcular_niveles(
                senal["tipo"], senal["precio"], senal["zona_ob"], senal["atr"]
            )
            sym = broker.info_simbolo()
            lote = risk.calcular_lote(info["balance"], niveles["distancia_sl"], sym)
            if lote <= 0:
                logger.warning("Lote calculado = 0. Operacion omitida.")
                time.sleep(INTERVALO_LOOP_SEG)
                continue

            # Abrir operacion
            resultado = broker.abrir_operacion(
                senal["tipo"], lote, niveles["sl"], niveles["tp3"], "XAUUSD-SMC"
            )
            if resultado is not None:
                risk.registrar_apertura(senal["tipo"])
                estado.posicion_meta = {
                    "tipo": senal["tipo"],
                    "precio_entrada": senal["precio"],
                    "sl": niveles["sl"],
                    "tp3": niveles["tp3"],
                    "distancia_sl": niveles["distancia_sl"],
                    "atr": senal["atr"],
                    "lote_inicial": lote,
                    "motivo": senal["motivo"],
                    "hora_apertura": datetime.now(),
                }
                notifier.notificar_apertura(
                    senal["tipo"], senal["precio"], lote,
                    niveles["sl"], niveles["tp3"], senal["motivo"]
                )

            time.sleep(INTERVALO_LOOP_SEG)

        except KeyboardInterrupt:
            logger.info("Detencion manual solicitada. Cerrando robot.")
            notifier.enviar("🛑 Robot XAUUSD detenido manualmente.")
            broker.desconectar()
            break
        except Exception as e:
            logger.error(f"Error en loop principal: {e}")
            logger.error(traceback.format_exc())
            time.sleep(INTERVALO_LOOP_SEG)


# ---------------------------------------------------------------------- #
# Punto de entrada
# ---------------------------------------------------------------------- #
def main():
    config = cargar_config()
    logger = configurar_logger()
    modo = config.get("modo", "demo").lower()

    logger.info(f"=== Robot XAUUSD SMC | modo={modo} ===")

    if modo == "backtest":
        bt = Backtester(config, logger)
        try:
            bt.ejecutar()
        except Exception as e:
            logger.error(f"Error en backtest: {e}")
            logger.error(traceback.format_exc())
        return

    if modo not in ("real", "demo"):
        logger.error(f"Modo desconocido: {modo}. Usa real, demo o backtest.")
        sys.exit(1)

    loop_trading(config, logger)


if __name__ == "__main__":
    main()
