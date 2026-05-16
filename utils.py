"""
utils.py
Funciones auxiliares: carga de configuracion, logging, manejo de tiempo GMT
y registro de operaciones en CSV.
"""

import json
import os
import csv
import logging
from datetime import datetime, time as dtime

import pytz

GMT = pytz.timezone("GMT")

LOG_FILE = "trading_log.txt"
CSV_FILE = "operaciones.csv"

CSV_CABECERA = [
    "timestamp", "tipo", "precio_entrada", "stop_loss", "take_profit",
    "lotaje", "motivo_entrada", "precio_cierre", "motivo_cierre",
    "pnl_usd", "balance_final", "win_rate_acumulado"
]


def cargar_config(ruta="config.json"):
    """Carga el archivo de configuracion JSON. Permite override local."""
    ruta_local = "config.local.json"
    ruta_final = ruta_local if os.path.exists(ruta_local) else ruta
    if not os.path.exists(ruta_final):
        raise FileNotFoundError(f"No se encontro el archivo de configuracion: {ruta_final}")
    with open(ruta_final, "r", encoding="utf-8") as f:
        config = json.load(f)
    return config


def configurar_logger(nombre="robot_xauusd"):
    """Configura un logger que escribe en consola y en trading_log.txt."""
    logger = logging.getLogger(nombre)
    if logger.handlers:
        return logger
    logger.setLevel(logging.INFO)

    formato = logging.Formatter(
        "%(asctime)s [%(levelname)s] %(message)s",
        datefmt="%Y-%m-%d %H:%M:%S GMT"
    )
    logging.Formatter.converter = lambda *args: datetime.now(GMT).timetuple()

    consola = logging.StreamHandler()
    consola.setFormatter(formato)
    logger.addHandler(consola)

    archivo = logging.FileHandler(LOG_FILE, encoding="utf-8")
    archivo.setFormatter(formato)
    logger.addHandler(archivo)

    return logger


def ahora_gmt():
    """Devuelve la hora actual en GMT."""
    return datetime.now(GMT)


def parse_hora(texto):
    """Convierte 'HH:MM' a un objeto datetime.time."""
    horas, minutos = texto.split(":")
    return dtime(int(horas), int(minutos))


def en_rango_horario(momento, inicio_txt, fin_txt):
    """Indica si la hora de 'momento' esta dentro de [inicio, fin] (GMT)."""
    inicio = parse_hora(inicio_txt)
    fin = parse_hora(fin_txt)
    actual = momento.time()
    return inicio <= actual <= fin


def inicializar_csv(ruta=CSV_FILE):
    """Crea el CSV con cabecera si no existe."""
    if not os.path.exists(ruta):
        with open(ruta, "w", newline="", encoding="utf-8") as f:
            writer = csv.writer(f)
            writer.writerow(CSV_CABECERA)


def registrar_operacion_csv(datos, ruta=CSV_FILE):
    """
    Registra una operacion cerrada en el CSV.
    'datos' debe ser un dict con las claves de CSV_CABECERA.
    """
    inicializar_csv(ruta)
    fila = [datos.get(col, "") for col in CSV_CABECERA]
    with open(ruta, "a", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(fila)


def calcular_win_rate(ruta=CSV_FILE):
    """Calcula el win rate acumulado leyendo el CSV de operaciones."""
    if not os.path.exists(ruta):
        return 0.0
    ganadoras = 0
    total = 0
    with open(ruta, "r", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for fila in reader:
            try:
                pnl = float(fila.get("pnl_usd", 0))
            except (ValueError, TypeError):
                continue
            total += 1
            if pnl > 0:
                ganadoras += 1
    if total == 0:
        return 0.0
    return round((ganadoras / total) * 100, 2)
