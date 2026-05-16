"""
broker.py
Conexion y operaciones con MetaTrader 5.
Gestiona conexion automatica, reconexion, validacion de simbolo,
lectura de balance/equity y envio/gestion de ordenes.
"""

import time

try:
    import MetaTrader5 as mt5
except ImportError:  # Permite importar el modulo en backtest sin MT5 instalado
    mt5 = None

import pandas as pd


# Mapeo de timeframes en texto a constantes de MT5
def _tf_map():
    if mt5 is None:
        return {}
    return {
        "M1": mt5.TIMEFRAME_M1,
        "M5": mt5.TIMEFRAME_M5,
        "M15": mt5.TIMEFRAME_M15,
        "M30": mt5.TIMEFRAME_M30,
        "H1": mt5.TIMEFRAME_H1,
        "H4": mt5.TIMEFRAME_H4,
        "D1": mt5.TIMEFRAME_D1,
    }


class Broker:
    """Encapsula toda la interaccion con MetaTrader 5."""

    def __init__(self, config, logger):
        self.config = config
        self.logger = logger
        self.simbolo = config["trading"]["simbolo"]
        self.magic = config["trading"]["magic_number"]
        self.conectado = False

        if mt5 is None:
            raise RuntimeError(
                "La libreria MetaTrader5 no esta instalada. "
                "Instalala con: pip install MetaTrader5"
            )

    # ------------------------------------------------------------------ #
    # Conexion
    # ------------------------------------------------------------------ #
    def conectar(self):
        """Inicializa y autentica la conexion con MT5."""
        cfg = self.config["mt5"]
        kwargs = {}
        if cfg.get("path"):
            kwargs["path"] = cfg["path"]

        if not mt5.initialize(**kwargs):
            self.logger.error(f"Fallo mt5.initialize(): {mt5.last_error()}")
            return False

        # Login si se proporcionan credenciales
        if cfg.get("login"):
            autenticado = mt5.login(
                login=int(cfg["login"]),
                password=cfg.get("password", ""),
                server=cfg.get("server", "")
            )
            if not autenticado:
                self.logger.error(f"Fallo login MT5: {mt5.last_error()}")
                return False

        if not self.validar_simbolo():
            return False

        self.conectado = True
        cuenta = mt5.account_info()
        if cuenta:
            self.logger.info(
                f"Conectado a MT5 | Cuenta {cuenta.login} | "
                f"Balance {cuenta.balance:.2f} {cuenta.currency}"
            )
        return True

    def asegurar_conexion(self):
        """Verifica la conexion y reconecta con backoff si se perdio."""
        if mt5.terminal_info() is not None and mt5.account_info() is not None:
            return True

        self.logger.warning("Conexion con MT5 perdida. Reintentando...")
        self.conectado = False
        for intento in range(4):
            espera = 2 ** intento
            time.sleep(espera)
            try:
                mt5.shutdown()
            except Exception:
                pass
            if self.conectar():
                self.logger.info("Reconexion con MT5 exitosa.")
                return True
            self.logger.warning(f"Reintento {intento + 1}/4 fallido.")
        self.logger.error("No se pudo restablecer la conexion con MT5.")
        return False

    def validar_simbolo(self):
        """Comprueba que el simbolo exista y este disponible para operar."""
        info = mt5.symbol_info(self.simbolo)
        if info is None:
            self.logger.error(f"El simbolo {self.simbolo} no existe en el broker.")
            return False
        if not info.visible:
            if not mt5.symbol_select(self.simbolo, True):
                self.logger.error(f"No se pudo activar el simbolo {self.simbolo}.")
                return False
        self.logger.info(f"Simbolo {self.simbolo} validado correctamente.")
        return True

    def desconectar(self):
        """Cierra la conexion con MT5."""
        try:
            mt5.shutdown()
        except Exception:
            pass
        self.conectado = False

    # ------------------------------------------------------------------ #
    # Informacion de cuenta
    # ------------------------------------------------------------------ #
    def info_cuenta(self):
        """Devuelve un dict con balance, equity y margen libre."""
        cuenta = mt5.account_info()
        if cuenta is None:
            return None
        margen_libre_pct = 100.0
        if cuenta.equity > 0 and cuenta.margin > 0:
            margen_libre_pct = (cuenta.margin_free / cuenta.equity) * 100
        return {
            "balance": cuenta.balance,
            "equity": cuenta.equity,
            "margin": cuenta.margin,
            "margin_free": cuenta.margin_free,
            "margen_libre_pct": margen_libre_pct,
            "currency": cuenta.currency,
        }

    def info_simbolo(self):
        """Devuelve el objeto symbol_info de MT5 para el simbolo."""
        return mt5.symbol_info(self.simbolo)

    def spread_actual_puntos(self):
        """Spread actual del simbolo en puntos."""
        tick = mt5.symbol_info_tick(self.simbolo)
        info = mt5.symbol_info(self.simbolo)
        if tick is None or info is None:
            return None
        return (tick.ask - tick.bid) / info.point

    # ------------------------------------------------------------------ #
    # Datos de mercado
    # ------------------------------------------------------------------ #
    def obtener_velas(self, timeframe, cantidad=300):
        """
        Descarga 'cantidad' velas del timeframe indicado (texto: 'H1', 'M15'...).
        Devuelve un DataFrame de pandas con columnas OHLC + tick_volume.
        """
        tf = _tf_map().get(timeframe)
        if tf is None:
            raise ValueError(f"Timeframe no soportado: {timeframe}")
        rates = mt5.copy_rates_from_pos(self.simbolo, tf, 0, cantidad)
        if rates is None or len(rates) == 0:
            self.logger.error(f"No se pudieron obtener velas {timeframe}.")
            return None
        df = pd.DataFrame(rates)
        df["time"] = pd.to_datetime(df["time"], unit="s")
        return df

    # ------------------------------------------------------------------ #
    # Operaciones
    # ------------------------------------------------------------------ #
    def posiciones_abiertas(self):
        """Lista de posiciones abiertas del simbolo y magic number propios."""
        posiciones = mt5.positions_get(symbol=self.simbolo)
        if posiciones is None:
            return []
        return [p for p in posiciones if p.magic == self.magic]

    def abrir_operacion(self, tipo, lote, sl, tp, comentario="XAUUSD-SMC"):
        """
        Abre una operacion de mercado.
        tipo: 'BUY' o 'SELL'. Devuelve el resultado de order_send o None.
        """
        tick = mt5.symbol_info_tick(self.simbolo)
        info = mt5.symbol_info(self.simbolo)
        if tick is None or info is None:
            self.logger.error("No hay datos de tick/simbolo para abrir operacion.")
            return None

        if tipo == "BUY":
            order_type = mt5.ORDER_TYPE_BUY
            precio = tick.ask
        else:
            order_type = mt5.ORDER_TYPE_SELL
            precio = tick.bid

        request = {
            "action": mt5.TRADE_ACTION_DEAL,
            "symbol": self.simbolo,
            "volume": float(lote),
            "type": order_type,
            "price": precio,
            "sl": float(sl),
            "tp": float(tp),
            "deviation": 20,
            "magic": self.magic,
            "comment": comentario,
            "type_time": mt5.ORDER_TIME_GTC,
            "type_filling": mt5.ORDER_FILLING_IOC,
        }

        resultado = mt5.order_send(request)
        if resultado is None or resultado.retcode != mt5.TRADE_RETCODE_DONE:
            codigo = resultado.retcode if resultado else "None"
            self.logger.error(f"Error al abrir {tipo}: retcode={codigo} {mt5.last_error()}")
            return None

        self.logger.info(
            f"Operacion {tipo} abierta | lote {lote} | precio {precio:.2f} | "
            f"SL {sl:.2f} | TP {tp:.2f}"
        )
        return resultado

    def cerrar_parcial(self, posicion, volumen):
        """Cierra parcial o totalmente una posicion existente."""
        tick = mt5.symbol_info_tick(self.simbolo)
        if tick is None:
            return None

        if posicion.type == mt5.POSITION_TYPE_BUY:
            order_type = mt5.ORDER_TYPE_SELL
            precio = tick.bid
        else:
            order_type = mt5.ORDER_TYPE_BUY
            precio = tick.ask

        volumen = round(min(volumen, posicion.volume), 2)
        request = {
            "action": mt5.TRADE_ACTION_DEAL,
            "symbol": self.simbolo,
            "volume": float(volumen),
            "type": order_type,
            "position": posicion.ticket,
            "price": precio,
            "deviation": 20,
            "magic": self.magic,
            "comment": "cierre-parcial",
            "type_time": mt5.ORDER_TIME_GTC,
            "type_filling": mt5.ORDER_FILLING_IOC,
        }
        resultado = mt5.order_send(request)
        if resultado is None or resultado.retcode != mt5.TRADE_RETCODE_DONE:
            self.logger.error(f"Error en cierre parcial: {mt5.last_error()}")
            return None
        self.logger.info(f"Cierre parcial {volumen} lotes en ticket {posicion.ticket}.")
        return resultado

    def cerrar_total(self, posicion, motivo="manual"):
        """Cierra completamente una posicion."""
        res = self.cerrar_parcial(posicion, posicion.volume)
        if res:
            self.logger.info(f"Posicion {posicion.ticket} cerrada ({motivo}).")
        return res

    def modificar_sl_tp(self, posicion, sl=None, tp=None):
        """Modifica el SL/TP de una posicion abierta (break-even / trailing)."""
        request = {
            "action": mt5.TRADE_ACTION_SLTP,
            "symbol": self.simbolo,
            "position": posicion.ticket,
            "sl": float(sl) if sl is not None else posicion.sl,
            "tp": float(tp) if tp is not None else posicion.tp,
            "magic": self.magic,
        }
        resultado = mt5.order_send(request)
        if resultado is None or resultado.retcode != mt5.TRADE_RETCODE_DONE:
            self.logger.error(f"Error al modificar SL/TP: {mt5.last_error()}")
            return None
        return resultado
