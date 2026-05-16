"""
risk_manager.py
Calculo de lotaje y control de limites de riesgo.

Responsabilidades:
- Calcular el tamano del lote segun balance, distancia al SL y valor del pip.
- Calcular niveles de SL y TP escalonados.
- Aplicar limites: operaciones diarias, pausa por perdidas, drawdown diario/total.
"""

from datetime import datetime, timedelta

from utils import ahora_gmt


class RiskManager:
    """Gestiona el riesgo del robot."""

    def __init__(self, config, logger):
        self.config = config
        self.logger = logger
        t = config["trading"]
        r = config["riesgo"]
        g = config["gestion_operacion"]

        self.porcentaje_riesgo = t["porcentaje_riesgo"]
        self.max_ops_dia = t["max_operaciones_dia"]
        self.margen_libre_min = t["margen_libre_minimo_pct"]

        self.perdidas_para_pausa = r["pausa_tras_perdidas_consecutivas"]
        self.horas_pausa = r["horas_pausa"]
        self.dd_diario_pct = r["drawdown_diario_pct"]
        self.dd_total_pct = r["drawdown_total_pct"]
        self.min_entre_ops = r["minutos_entre_operaciones"]

        self.atr_mult_sl = g["atr_multiplicador_sl"]
        self.tp_rr = [g["tp1_rr"], g["tp2_rr"], g["tp3_rr"]]

        # Estado de la sesion
        self.balance_inicial_total = None
        self.balance_apertura_dia = None
        self.dia_actual = None
        self.ops_hoy = 0
        self.perdidas_consecutivas = 0
        self.pausa_hasta = None
        self.detenido_total = False
        self.ultima_op_cierre = None
        self.direcciones_hoy = set()

    # ------------------------------------------------------------------ #
    # Inicializacion / cambio de dia
    # ------------------------------------------------------------------ #
    def iniciar_sesion(self, balance):
        """Registra el balance inicial total al arrancar el robot."""
        self.balance_inicial_total = balance
        self._reset_dia(balance)

    def _reset_dia(self, balance):
        self.dia_actual = ahora_gmt().date()
        self.balance_apertura_dia = balance
        self.ops_hoy = 0
        self.direcciones_hoy = set()
        self.logger.info(
            f"Nuevo dia de trading {self.dia_actual} | "
            f"Balance apertura {balance:.2f}"
        )

    def verificar_nuevo_dia(self, balance):
        """Resetea contadores diarios si cambio el dia GMT."""
        if self.dia_actual != ahora_gmt().date():
            self._reset_dia(balance)

    # ------------------------------------------------------------------ #
    # Calculo de lotaje
    # ------------------------------------------------------------------ #
    def calcular_lote(self, balance, distancia_sl_usd, symbol_info):
        """
        Calcula el lote arriesgando 'porcentaje_riesgo' % del balance.

        distancia_sl_usd: distancia precio-SL en USD (precio del oro).
        symbol_info: objeto symbol_info de MT5.
        """
        if distancia_sl_usd <= 0:
            return 0.0

        riesgo_usd = balance * (self.porcentaje_riesgo / 100.0)

        # Valor de un movimiento de 1.00 USD del precio por 1 lote.
        # XAUUSD: contrato 100 oz -> 1 lote mueve 100 USD por cada 1.00 de precio.
        tick_size = symbol_info.trade_tick_size or symbol_info.point
        tick_value = symbol_info.trade_tick_value
        valor_por_usd = tick_value / tick_size if tick_size else 100.0

        perdida_por_lote = distancia_sl_usd * valor_por_usd
        if perdida_por_lote <= 0:
            return 0.0

        lote = riesgo_usd / perdida_por_lote

        # Ajustar a los limites del broker
        paso = symbol_info.volume_step or 0.01
        lote = round(lote / paso) * paso
        lote = max(symbol_info.volume_min, min(lote, symbol_info.volume_max))
        return round(lote, 2)

    def calcular_niveles(self, tipo, precio_entrada, zona_ob, atr):
        """
        Calcula SL y los 3 TP escalonados.

        SL = al otro lado del Order Block + 1.5 x ATR de margen.
        TP_n = precio_entrada +/- (distancia_SL * rr_n).
        """
        margen = self.atr_mult_sl * atr
        if tipo == "BUY":
            base_sl = zona_ob[0] if zona_ob else precio_entrada - atr
            sl = base_sl - margen
            dist = precio_entrada - sl
            tps = [precio_entrada + dist * rr for rr in self.tp_rr]
        else:
            base_sl = zona_ob[1] if zona_ob else precio_entrada + atr
            sl = base_sl + margen
            dist = sl - precio_entrada
            tps = [precio_entrada - dist * rr for rr in self.tp_rr]

        return {
            "sl": round(sl, 2),
            "distancia_sl": round(abs(dist), 2),
            "tp1": round(tps[0], 2),
            "tp2": round(tps[1], 2),
            "tp3": round(tps[2], 2),
        }

    # ------------------------------------------------------------------ #
    # Control de limites
    # ------------------------------------------------------------------ #
    def puede_operar(self, info_cuenta, tipo_senal):
        """
        Comprueba todos los limites de riesgo.
        Devuelve (True, "") si se puede operar, o (False, motivo).
        """
        balance = info_cuenta["balance"]
        equity = info_cuenta["equity"]

        if self.detenido_total:
            return False, "Robot detenido por drawdown total."

        # Drawdown total
        if self.balance_inicial_total:
            dd_total = (1 - equity / self.balance_inicial_total) * 100
            if dd_total >= self.dd_total_pct:
                self.detenido_total = True
                self.logger.error(
                    f"PARADA TOTAL: drawdown {dd_total:.2f}% >= {self.dd_total_pct}%"
                )
                return False, "Drawdown total alcanzado."

        # Drawdown diario
        if self.balance_apertura_dia:
            dd_dia = (1 - equity / self.balance_apertura_dia) * 100
            if dd_dia >= self.dd_diario_pct:
                return False, f"Drawdown diario {dd_dia:.2f}% alcanzado."

        # Pausa por perdidas consecutivas
        if self.pausa_hasta and ahora_gmt() < self.pausa_hasta:
            return False, f"En pausa hasta {self.pausa_hasta:%H:%M} GMT."

        # Maximo de operaciones por dia
        if self.ops_hoy >= self.max_ops_dia:
            return False, f"Maximo de {self.max_ops_dia} operaciones diarias alcanzado."

        # No repetir misma direccion en el mismo dia
        if tipo_senal in self.direcciones_hoy:
            return False, f"Ya se opero en direccion {tipo_senal} hoy."

        # Tiempo minimo entre operaciones
        if self.ultima_op_cierre:
            delta = ahora_gmt() - self.ultima_op_cierre
            if delta < timedelta(minutes=self.min_entre_ops):
                restante = self.min_entre_ops - int(delta.total_seconds() / 60)
                return False, f"Esperar {restante} min desde ultima operacion."

        # Margen libre
        if info_cuenta["margen_libre_pct"] < self.margen_libre_min:
            return False, f"Margen libre {info_cuenta['margen_libre_pct']:.1f}% insuficiente."

        return True, ""

    # ------------------------------------------------------------------ #
    # Actualizacion de estado tras operaciones
    # ------------------------------------------------------------------ #
    def registrar_apertura(self, tipo):
        """Actualiza contadores al abrir una operacion."""
        self.ops_hoy += 1
        self.direcciones_hoy.add(tipo)

    def registrar_cierre(self, pnl):
        """Actualiza estado al cerrar una operacion (gestiona pausas)."""
        self.ultima_op_cierre = ahora_gmt()
        if pnl < 0:
            self.perdidas_consecutivas += 1
            if self.perdidas_consecutivas >= self.perdidas_para_pausa:
                self.pausa_hasta = ahora_gmt() + timedelta(hours=self.horas_pausa)
                self.logger.warning(
                    f"{self.perdidas_consecutivas} perdidas consecutivas. "
                    f"Pausa de {self.horas_pausa}h hasta {self.pausa_hasta:%H:%M} GMT."
                )
                self.perdidas_consecutivas = 0
        else:
            self.perdidas_consecutivas = 0
