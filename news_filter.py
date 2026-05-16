"""
news_filter.py
Filtro de calendario economico. Descarga noticias de alto impacto desde
Forex Factory (feed semanal JSON) y bloquea operaciones en una ventana
de +/- N minutos alrededor de eventos clave (NFP, FOMC, CPI, decisiones
de tipos de FED/BCE).
"""

from datetime import datetime, timedelta

import requests
import pytz

GMT = pytz.timezone("GMT")

# Feed semanal publico de Forex Factory
FF_URL = "https://nfs.faireconomy.media/ff_calendar_thisweek.json"


class NewsFilter:
    """Gestiona el calendario economico y el bloqueo por noticias."""

    def __init__(self, config, logger):
        n = config["noticias"]
        self.min_antes = n["minutos_bloqueo_antes"]
        self.min_despues = n["minutos_bloqueo_despues"]
        self.palabras = [p.lower() for p in n["palabras_alto_impacto"]]
        self.logger = logger
        self.eventos = []
        self.ultima_actualizacion = None

    def actualizar_calendario(self):
        """Descarga y filtra los eventos de alto impacto de la semana."""
        try:
            resp = requests.get(FF_URL, timeout=15)
            resp.raise_for_status()
            datos = resp.json()
        except (requests.RequestException, ValueError) as e:
            self.logger.error(f"No se pudo descargar calendario economico: {e}")
            return

        eventos = []
        for ev in datos:
            impacto = str(ev.get("impact", "")).lower()
            titulo = str(ev.get("title", "")).lower()
            moneda = str(ev.get("country", "")).upper()

            relevante = impacto == "high" or any(p in titulo for p in self.palabras)
            if not relevante:
                continue
            # Centrarse en eventos USD y EUR (oro reacciona a USD principalmente)
            if moneda not in ("USD", "EUR", ""):
                continue

            fecha_txt = ev.get("date")
            if not fecha_txt:
                continue
            try:
                # Formato ISO con zona horaria, ej: 2026-05-16T12:30:00-04:00
                dt = datetime.fromisoformat(fecha_txt)
                dt_gmt = dt.astimezone(GMT)
            except (ValueError, TypeError):
                continue

            eventos.append({"titulo": ev.get("title", ""), "hora": dt_gmt})

        self.eventos = eventos
        self.ultima_actualizacion = datetime.now(GMT)
        self.logger.info(f"Calendario actualizado: {len(eventos)} eventos de alto impacto.")

    def _necesita_actualizar(self):
        if self.ultima_actualizacion is None:
            return True
        return (datetime.now(GMT) - self.ultima_actualizacion) > timedelta(hours=6)

    def bloqueado_por_noticia(self, momento=None):
        """
        Devuelve (True, evento) si 'momento' (GMT) cae en la ventana de
        bloqueo de algun evento de alto impacto.
        """
        if self._necesita_actualizar():
            self.actualizar_calendario()

        momento = momento or datetime.now(GMT)
        for ev in self.eventos:
            inicio = ev["hora"] - timedelta(minutes=self.min_antes)
            fin = ev["hora"] + timedelta(minutes=self.min_despues)
            if inicio <= momento <= fin:
                return True, ev["titulo"]
        return False, None
