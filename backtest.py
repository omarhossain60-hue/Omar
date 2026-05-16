"""
backtest.py
Motor de backtesting de la estrategia SMC sobre datos historicos de XAUUSD.

Descarga historico (>= 2 anos) desde MT5, simula la estrategia barra a barra
en M15 con confluencia multi-timeframe, y genera un reporte con:
total operaciones, win rate, profit factor, max drawdown, sharpe ratio,
beneficio total. Exporta la curva de balance a PNG.
"""

import os
from datetime import datetime

import numpy as np
import pandas as pd

try:
    import MetaTrader5 as mt5
except ImportError:
    mt5 = None

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

import strategy as estr

CARPETA_REPORTES = "reportes"


def _resample(df_m15, regla):
    """Reagrupa velas M15 a un timeframe superior (regla pandas)."""
    df = df_m15.set_index("time")
    agg = {
        "open": "first", "high": "max", "low": "min",
        "close": "last", "tick_volume": "sum",
    }
    out = df.resample(regla).agg(agg).dropna().reset_index()
    return out


class Backtester:
    """Ejecuta la simulacion historica de la estrategia."""

    def __init__(self, config, logger):
        self.config = config
        self.logger = logger
        self.simbolo = config["trading"]["simbolo"]
        self.balance_inicial = config["backtest"]["balance_inicial"]
        self.anos = config["backtest"]["anos_historico"]
        self.estrategia = estr.Estrategia(config, logger)
        self.rm_cfg = config["gestion_operacion"]
        self.riesgo_pct = config["trading"]["porcentaje_riesgo"]

    # ------------------------------------------------------------------ #
    # Descarga de datos
    # ------------------------------------------------------------------ #
    def descargar_historico(self):
        """Descarga velas M15 de los ultimos 'anos' anos desde MT5."""
        if mt5 is None:
            raise RuntimeError("MetaTrader5 no disponible para descargar historico.")
        if not mt5.initialize():
            raise RuntimeError(f"No se pudo inicializar MT5: {mt5.last_error()}")

        barras = int(self.anos * 365 * 24 * 4)  # M15 -> 4 velas/hora
        rates = mt5.copy_rates_from_pos(self.simbolo, mt5.TIMEFRAME_M15, 0, barras)
        mt5.shutdown()
        if rates is None or len(rates) == 0:
            raise RuntimeError("No se pudo descargar historico de XAUUSD.")

        df = pd.DataFrame(rates)
        df["time"] = pd.to_datetime(df["time"], unit="s")
        self.logger.info(f"Historico descargado: {len(df)} velas M15.")
        return df

    # ------------------------------------------------------------------ #
    # Simulacion
    # ------------------------------------------------------------------ #
    def simular(self, df_m15):
        """Recorre el historico barra a barra y simula operaciones."""
        balance = self.balance_inicial
        curva = [balance]
        operaciones = []
        posicion = None

        ventana_min = 800  # velas M15 necesarias para indicadores y TF superiores
        paso = 1

        for i in range(ventana_min, len(df_m15), paso):
            sub_m15 = df_m15.iloc[:i + 1].copy()
            ahora = sub_m15["time"].iloc[-1]
            precio = sub_m15["close"].iloc[-1]

            # Gestion de posicion abierta
            if posicion is not None:
                cerrada, balance = self._gestionar_posicion(
                    posicion, sub_m15, balance, operaciones
                )
                if cerrada:
                    posicion = None
                curva.append(balance)
                continue

            # Construir timeframes superiores por resample
            m5 = sub_m15  # aproximacion: M5 ~ M15 en backtest
            h1 = _resample(sub_m15, "1h")
            h4 = _resample(sub_m15, "4h")
            if len(h1) < 210 or len(h4) < 20:
                curva.append(balance)
                continue

            velas = {"H4": h4, "H1": h1, "M15": sub_m15, "M5": m5}
            senal = self.estrategia.analizar(velas)
            if senal:
                posicion = self._abrir(senal, balance, ahora)
            curva.append(balance)

        return operaciones, curva

    def _abrir(self, senal, balance, hora):
        """Crea una posicion simulada con SL/TP escalonados."""
        atr = senal["atr"]
        zona = senal["zona_ob"]
        precio = senal["precio"]
        margen = self.rm_cfg["atr_multiplicador_sl"] * atr

        if senal["tipo"] == "BUY":
            base_sl = zona[0] if zona else precio - atr
            sl = base_sl - margen
            dist = precio - sl
            tps = [precio + dist * self.rm_cfg[f"tp{n}_rr"] for n in (1, 2, 3)]
        else:
            base_sl = zona[1] if zona else precio + atr
            sl = base_sl + margen
            dist = sl - precio
            tps = [precio - dist * self.rm_cfg[f"tp{n}_rr"] for n in (1, 2, 3)]

        riesgo_usd = balance * (self.riesgo_pct / 100.0)
        # XAUUSD: 1 lote = 100 oz -> perdida = dist * 100 * lote
        lote = max(0.01, round(riesgo_usd / (abs(dist) * 100), 2))

        return {
            "tipo": senal["tipo"],
            "entrada": precio,
            "sl": sl,
            "tps": tps,
            "dist": abs(dist),
            "lote": lote,
            "hora_apertura": hora,
            "restante": 1.0,
            "be_movido": False,
            "pnl_acumulado": 0.0,
            "motivo": senal["motivo"],
        }

    def _gestionar_posicion(self, pos, sub_m15, balance, operaciones):
        """Gestiona TP escalonado, break-even y SL de una posicion simulada."""
        vela = sub_m15.iloc[-1]
        high, low = vela["high"], vela["low"]
        tipo = pos["tipo"]
        valor_oz = 100  # USD por punto de precio por lote

        def cerrar(precio_salida, motivo):
            pnl = (precio_salida - pos["entrada"]) * (1 if tipo == "BUY" else -1)
            pnl_usd = pnl * valor_oz * pos["lote"] * pos["restante"] \
                + pos["pnl_acumulado"]
            operaciones.append({
                "tipo": tipo, "entrada": pos["entrada"], "salida": precio_salida,
                "lote": pos["lote"], "pnl": pnl_usd, "motivo": pos["motivo"],
                "motivo_cierre": motivo, "hora": pos["hora_apertura"],
            })
            return balance + pnl_usd

        # Stop loss
        if (tipo == "BUY" and low <= pos["sl"]) or (tipo == "SELL" and high >= pos["sl"]):
            return True, cerrar(pos["sl"], "SL")

        niveles = [
            (0, self.rm_cfg["tp1_cierre_pct"] / 100.0),
            (1, self.rm_cfg["tp2_cierre_pct"] / 100.0),
            (2, self.rm_cfg["tp3_cierre_pct"] / 100.0),
        ]
        for idx, frac in niveles:
            tp = pos["tps"][idx]
            alcanzado = (tipo == "BUY" and high >= tp) or (tipo == "SELL" and low <= tp)
            if not alcanzado:
                continue
            # Realizar parcial
            pnl = (tp - pos["entrada"]) * (1 if tipo == "BUY" else -1)
            pos["pnl_acumulado"] += pnl * valor_oz * pos["lote"] * frac
            pos["restante"] = round(pos["restante"] - frac, 4)

            if idx == 0 and not pos["be_movido"]:
                pos["sl"] = pos["entrada"]
                pos["be_movido"] = True
            if pos["restante"] <= 0.001:
                operaciones.append({
                    "tipo": tipo, "entrada": pos["entrada"], "salida": tp,
                    "lote": pos["lote"], "pnl": pos["pnl_acumulado"],
                    "motivo": pos["motivo"], "motivo_cierre": "TP final",
                    "hora": pos["hora_apertura"],
                })
                return True, balance + pos["pnl_acumulado"]

        return False, balance

    # ------------------------------------------------------------------ #
    # Reporte
    # ------------------------------------------------------------------ #
    def generar_reporte(self, operaciones, curva):
        """Calcula metricas y exporta grafica de balance."""
        os.makedirs(CARPETA_REPORTES, exist_ok=True)

        if not operaciones:
            self.logger.warning("El backtest no genero operaciones.")
            return {}

        pnls = np.array([o["pnl"] for o in operaciones])
        ganadoras = pnls[pnls > 0]
        perdedoras = pnls[pnls < 0]

        total = len(pnls)
        win_rate = len(ganadoras) / total * 100 if total else 0
        bruto_ganado = ganadoras.sum()
        bruto_perdido = abs(perdedoras.sum())
        profit_factor = bruto_ganado / bruto_perdido if bruto_perdido > 0 else float("inf")

        curva_np = np.array(curva)
        picos = np.maximum.accumulate(curva_np)
        drawdowns = (picos - curva_np) / picos
        max_dd = drawdowns.max() * 100 if len(drawdowns) else 0

        rendimientos = np.diff(curva_np) / curva_np[:-1]
        sharpe = 0.0
        if rendimientos.std() > 0:
            sharpe = (rendimientos.mean() / rendimientos.std()) * np.sqrt(252)

        beneficio = curva_np[-1] - self.balance_inicial

        reporte = {
            "total_operaciones": total,
            "ganadoras": int(len(ganadoras)),
            "perdedoras": int(len(perdedoras)),
            "win_rate": round(win_rate, 2),
            "profit_factor": round(profit_factor, 2),
            "max_drawdown_pct": round(max_dd, 2),
            "sharpe_ratio": round(sharpe, 2),
            "beneficio_total": round(beneficio, 2),
            "balance_final": round(curva_np[-1], 2),
        }

        # Grafica de evolucion del balance
        ts = datetime.now().strftime("%Y%m%d_%H%M%S")
        ruta_png = os.path.join(CARPETA_REPORTES, f"backtest_balance_{ts}.png")
        plt.figure(figsize=(12, 6))
        plt.plot(curva_np, color="#1f77b4", linewidth=1.2)
        plt.title(f"Evolucion del balance - {self.simbolo}")
        plt.xlabel("Velas procesadas")
        plt.ylabel("Balance (USD)")
        plt.grid(True, alpha=0.3)
        plt.tight_layout()
        plt.savefig(ruta_png, dpi=120)
        plt.close()
        reporte["grafica"] = ruta_png

        self.logger.info("===== REPORTE BACKTEST =====")
        for k, v in reporte.items():
            self.logger.info(f"  {k}: {v}")
        return reporte

    def ejecutar(self):
        """Flujo completo: descargar -> simular -> reportar."""
        df = self.descargar_historico()
        operaciones, curva = self.simular(df)
        return self.generar_reporte(operaciones, curva)
