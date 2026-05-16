"""
strategy.py
Logica de analisis y generacion de senales.
Estrategia: Smart Money Concepts + confluencia multi-timeframe.

Analisis de tendencia : H4 (estructura) y H1 (EMA50/EMA200, Order Blocks, FVG)
Analisis de entrada   : M15 / M5 (RSI, MACD, vela de confirmacion, ATR, volumen)
"""

import numpy as np
import pandas as pd
import pandas_ta as ta


# ---------------------------------------------------------------------- #
# Indicadores
# ---------------------------------------------------------------------- #
def _añadir_indicadores(df):
    """Agrega EMA, RSI, MACD, ATR, Bollinger y media de volumen al DataFrame."""
    df = df.copy()
    df["ema50"] = ta.ema(df["close"], length=50)
    df["ema200"] = ta.ema(df["close"], length=200)
    df["rsi"] = ta.rsi(df["close"], length=14)
    df["atr"] = ta.atr(df["high"], df["low"], df["close"], length=14)
    df["atr_media20"] = df["atr"].rolling(20).mean()

    macd = ta.macd(df["close"], fast=12, slow=26, signal=9)
    if macd is not None and not macd.empty:
        df["macd"] = macd.iloc[:, 0]
        df["macd_hist"] = macd.iloc[:, 1]
        df["macd_signal"] = macd.iloc[:, 2]

    bb = ta.bbands(df["close"], length=20, std=2)
    if bb is not None and not bb.empty:
        df["bb_lower"] = bb.iloc[:, 0]
        df["bb_mid"] = bb.iloc[:, 1]
        df["bb_upper"] = bb.iloc[:, 2]
        df["bb_ancho"] = (df["bb_upper"] - df["bb_lower"]) / df["bb_mid"]

    df["vol_media20"] = df["tick_volume"].rolling(20).mean()
    return df


# ---------------------------------------------------------------------- #
# Estructura de mercado (swing highs / lows)
# ---------------------------------------------------------------------- #
def _swings(df, ventana=3):
    """Detecta swing highs y swing lows usando una ventana fractal."""
    highs, lows = [], []
    for i in range(ventana, len(df) - ventana):
        tramo_alto = df["high"].iloc[i - ventana:i + ventana + 1]
        tramo_bajo = df["low"].iloc[i - ventana:i + ventana + 1]
        if df["high"].iloc[i] == tramo_alto.max():
            highs.append((i, df["high"].iloc[i]))
        if df["low"].iloc[i] == tramo_bajo.min():
            lows.append((i, df["low"].iloc[i]))
    return highs, lows


def estructura_mercado(df):
    """
    Determina la estructura: 'alcista' (HH-HL), 'bajista' (LH-LL) o 'rango'.
    """
    highs, lows = _swings(df)
    if len(highs) < 2 or len(lows) < 2:
        return "rango"
    hh = highs[-1][1] > highs[-2][1]
    hl = lows[-1][1] > lows[-2][1]
    lh = highs[-1][1] < highs[-2][1]
    ll = lows[-1][1] < lows[-2][1]
    if hh and hl:
        return "alcista"
    if lh and ll:
        return "bajista"
    return "rango"


# ---------------------------------------------------------------------- #
# Order Blocks y Fair Value Gaps
# ---------------------------------------------------------------------- #
def detectar_order_blocks(df, lookback=60):
    """
    Order Block = ultima vela contraria antes de un impulso fuerte.
    Devuelve la ultima zona OB alcista y bajista como (low, high).
    """
    ob_alcista = None
    ob_bajista = None
    sub = df.iloc[-lookback:].reset_index(drop=True)
    for i in range(1, len(sub) - 2):
        vela = sub.iloc[i]
        sig1 = sub.iloc[i + 1]
        sig2 = sub.iloc[i + 2]
        cuerpo_impulso = abs(sig1["close"] - sig1["open"]) + abs(sig2["close"] - sig2["open"])
        rango_medio = sub["high"].sub(sub["low"]).mean()

        # OB alcista: vela bajista seguida de impulso alcista
        if vela["close"] < vela["open"] and sig1["close"] > sig1["open"] \
                and cuerpo_impulso > rango_medio:
            ob_alcista = (vela["low"], vela["high"])
        # OB bajista: vela alcista seguida de impulso bajista
        if vela["close"] > vela["open"] and sig1["close"] < sig1["open"] \
                and cuerpo_impulso > rango_medio:
            ob_bajista = (vela["low"], vela["high"])
    return ob_alcista, ob_bajista


def detectar_fvg(df, lookback=60):
    """
    Fair Value Gap: hueco entre vela[i-1] y vela[i+1].
    FVG alcista: low[i+1] > high[i-1].  FVG bajista: high[i+1] < low[i-1].
    Devuelve la ultima zona FVG alcista y bajista como (min, max).
    """
    fvg_alcista = None
    fvg_bajista = None
    sub = df.iloc[-lookback:].reset_index(drop=True)
    for i in range(1, len(sub) - 1):
        prev = sub.iloc[i - 1]
        nxt = sub.iloc[i + 1]
        if nxt["low"] > prev["high"]:
            fvg_alcista = (prev["high"], nxt["low"])
        if nxt["high"] < prev["low"]:
            fvg_bajista = (nxt["high"], prev["low"])
    return fvg_alcista, fvg_bajista


def _precio_en_zona(precio, zona, tolerancia=0.0):
    """Indica si el precio esta dentro de una zona (low, high) con tolerancia."""
    if zona is None:
        return False
    low, high = zona
    return (low - tolerancia) <= precio <= (high + tolerancia)


# ---------------------------------------------------------------------- #
# Velas de confirmacion
# ---------------------------------------------------------------------- #
def vela_confirmacion_alcista(df):
    """Detecta martillo, envolvente alcista o pin bar alcista en la ultima vela."""
    if len(df) < 2:
        return False
    v = df.iloc[-1]
    prev = df.iloc[-2]
    cuerpo = abs(v["close"] - v["open"])
    rango = v["high"] - v["low"]
    if rango == 0:
        return False
    mecha_inf = min(v["open"], v["close"]) - v["low"]

    martillo = mecha_inf > cuerpo * 1.8 and (v["high"] - max(v["open"], v["close"])) < cuerpo
    envolvente = (v["close"] > v["open"] and prev["close"] < prev["open"]
                  and v["close"] >= prev["open"] and v["open"] <= prev["close"])
    pin_bar = mecha_inf / rango > 0.6 and v["close"] > v["open"]
    return bool(martillo or envolvente or pin_bar)


def vela_confirmacion_bajista(df):
    """Detecta estrella fugaz, envolvente bajista o pin bar bajista."""
    if len(df) < 2:
        return False
    v = df.iloc[-1]
    prev = df.iloc[-2]
    cuerpo = abs(v["close"] - v["open"])
    rango = v["high"] - v["low"]
    if rango == 0:
        return False
    mecha_sup = v["high"] - max(v["open"], v["close"])

    estrella = mecha_sup > cuerpo * 1.8 and (min(v["open"], v["close"]) - v["low"]) < cuerpo
    envolvente = (v["close"] < v["open"] and prev["close"] > prev["open"]
                  and v["close"] <= prev["open"] and v["open"] >= prev["close"])
    pin_bar = mecha_sup / rango > 0.6 and v["close"] < v["open"]
    return bool(estrella or envolvente or pin_bar)


# ---------------------------------------------------------------------- #
# RSI / MACD
# ---------------------------------------------------------------------- #
def rsi_saliendo_sobreventa(df):
    """RSI saliendo de zona 30-40 al alza."""
    if "rsi" not in df or len(df) < 3:
        return False
    r0 = df["rsi"].iloc[-1]
    r1 = df["rsi"].iloc[-2]
    return 30 <= r1 <= 45 and r0 > r1 and r0 > 35


def rsi_saliendo_sobrecompra(df):
    """RSI saliendo de zona 60-70 a la baja."""
    if "rsi" not in df or len(df) < 3:
        return False
    r0 = df["rsi"].iloc[-1]
    r1 = df["rsi"].iloc[-2]
    return 55 <= r1 <= 70 and r0 < r1 and r0 < 65


def macd_cruce_alcista(df):
    """Cruce alcista de MACD o histograma creciente positivo-tendente."""
    if "macd" not in df or len(df) < 3:
        return False
    cruce = df["macd"].iloc[-2] <= df["macd_signal"].iloc[-2] \
        and df["macd"].iloc[-1] > df["macd_signal"].iloc[-1]
    hist_creciente = df["macd_hist"].iloc[-1] > df["macd_hist"].iloc[-2] > df["macd_hist"].iloc[-3]
    return bool(cruce or hist_creciente)


def macd_cruce_bajista(df):
    """Cruce bajista de MACD o histograma decreciente."""
    if "macd" not in df or len(df) < 3:
        return False
    cruce = df["macd"].iloc[-2] >= df["macd_signal"].iloc[-2] \
        and df["macd"].iloc[-1] < df["macd_signal"].iloc[-1]
    hist_decreciente = df["macd_hist"].iloc[-1] < df["macd_hist"].iloc[-2] < df["macd_hist"].iloc[-3]
    return bool(cruce or hist_decreciente)


# ---------------------------------------------------------------------- #
# Filtros anti-falsas senales
# ---------------------------------------------------------------------- #
def rango_lateral(df):
    """True si las Bollinger Bands estan estrechas (mercado en rango)."""
    if "bb_ancho" not in df or len(df) < 50:
        return False
    ancho_actual = df["bb_ancho"].iloc[-1]
    ancho_medio = df["bb_ancho"].iloc[-50:].mean()
    return ancho_actual < ancho_medio * 0.6


def atr_suficiente(df_m15, minimo_usd):
    """Comprueba que el ATR de M15 supera el minimo y su media de 20."""
    if "atr" not in df_m15:
        return False
    atr = df_m15["atr"].iloc[-1]
    atr_media = df_m15["atr_media20"].iloc[-1]
    if pd.isna(atr) or pd.isna(atr_media):
        return False
    return atr >= minimo_usd and atr > atr_media


# ---------------------------------------------------------------------- #
# Generacion de senal con confluencia multi-timeframe
# ---------------------------------------------------------------------- #
class Estrategia:
    """Evalua todas las condiciones y devuelve una senal de trading."""

    def __init__(self, config, logger):
        self.config = config
        self.logger = logger
        self.atr_min = config["trading"]["atr_minimo_usd"]

    def analizar(self, velas):
        """
        velas: dict con DataFrames por timeframe -> {'H4','H1','M15','M5'}.
        Devuelve dict con la senal o None si no hay confluencia.
        """
        try:
            h4 = _añadir_indicadores(velas["H4"])
            h1 = _añadir_indicadores(velas["H1"])
            m15 = _añadir_indicadores(velas["M15"])
            m5 = _añadir_indicadores(velas["M5"])
        except Exception as e:
            self.logger.error(f"Error calculando indicadores: {e}")
            return None

        if len(h1) < 200 or len(m15) < 50:
            return None

        precio = h1["close"].iloc[-1]
        ema50 = h1["ema50"].iloc[-1]
        ema200 = h1["ema200"].iloc[-1]

        estruct_h4 = estructura_mercado(h4)
        ob_alc, ob_baj = detectar_order_blocks(h1)
        fvg_alc, fvg_baj = detectar_fvg(h1)

        # Filtros generales previos
        if rango_lateral(m15):
            return None
        if not atr_suficiente(m15, self.atr_min):
            return None

        senal = None

        # ---------------- SENAL DE COMPRA ---------------- #
        tendencia_alcista = precio > ema200 and ema50 > ema200
        en_zona_compra = _precio_en_zona(precio, ob_alc) or _precio_en_zona(precio, fvg_alc)
        if (tendencia_alcista
                and estruct_h4 == "alcista"
                and en_zona_compra
                and rsi_saliendo_sobreventa(m15)
                and macd_cruce_alcista(m15)
                and (vela_confirmacion_alcista(m5) or vela_confirmacion_alcista(m15))):
            zona = ob_alc if ob_alc else fvg_alc
            senal = {
                "tipo": "BUY",
                "precio": precio,
                "zona_ob": zona,
                "atr": m15["atr"].iloc[-1],
                "motivo": "SMC alcista: tendencia H1 + estructura H4 HH-HL + OB/FVG + RSI + MACD + vela",
            }

        # ---------------- SENAL DE VENTA ----------------- #
        tendencia_bajista = precio < ema200 and ema50 < ema200
        en_zona_venta = _precio_en_zona(precio, ob_baj) or _precio_en_zona(precio, fvg_baj)
        if senal is None and (tendencia_bajista
                              and estruct_h4 == "bajista"
                              and en_zona_venta
                              and rsi_saliendo_sobrecompra(m15)
                              and macd_cruce_bajista(m15)
                              and (vela_confirmacion_bajista(m5) or vela_confirmacion_bajista(m15))):
            zona = ob_baj if ob_baj else fvg_baj
            senal = {
                "tipo": "SELL",
                "precio": precio,
                "zona_ob": zona,
                "atr": m15["atr"].iloc[-1],
                "motivo": "SMC bajista: tendencia H1 + estructura H4 LH-LL + OB/FVG + RSI + MACD + vela",
            }

        return senal

    def senal_contraria_fuerte(self, velas, tipo_abierto):
        """
        Detecta si aparece una senal contraria fuerte para cerrar la
        operacion abierta antes de tiempo.
        """
        try:
            m15 = _añadir_indicadores(velas["M15"])
        except Exception:
            return False
        if tipo_abierto == "BUY":
            return macd_cruce_bajista(m15) and rsi_saliendo_sobrecompra(m15)
        if tipo_abierto == "SELL":
            return macd_cruce_alcista(m15) and rsi_saliendo_sobreventa(m15)
        return False
