"""
notifier.py
Notificaciones por Telegram: apertura/cierre de operaciones y reporte diario.
Si no hay token/chat_id configurados, las notificaciones se omiten silenciosamente.
"""

import requests


class Notifier:
    """Envia mensajes a un chat de Telegram via Bot API."""

    def __init__(self, config, logger):
        tg = config.get("telegram", {})
        self.token = tg.get("token_telegram", "").strip()
        self.chat_id = str(tg.get("chat_id", "")).strip()
        self.logger = logger
        self.activo = bool(self.token and self.chat_id)
        if not self.activo:
            self.logger.warning("Telegram no configurado: notificaciones desactivadas.")

    def enviar(self, mensaje):
        """Envia un mensaje de texto. No interrumpe el robot si falla."""
        if not self.activo:
            return
        url = f"https://api.telegram.org/bot{self.token}/sendMessage"
        payload = {"chat_id": self.chat_id, "text": mensaje, "parse_mode": "HTML"}
        try:
            resp = requests.post(url, data=payload, timeout=10)
            if resp.status_code != 200:
                self.logger.error(f"Telegram respondio {resp.status_code}: {resp.text}")
        except requests.RequestException as e:
            self.logger.error(f"Error enviando Telegram: {e}")

    def notificar_apertura(self, tipo, precio, lote, sl, tp, motivo):
        self.enviar(
            f"<b>OPERACION ABIERTA</b>\n"
            f"Tipo: {tipo}\n"
            f"Precio: {precio:.2f}\n"
            f"Lote: {lote}\n"
            f"SL: {sl:.2f}\n"
            f"TP final: {tp:.2f}\n"
            f"Motivo: {motivo}"
        )

    def notificar_cierre(self, tipo, precio_cierre, pnl, motivo, balance):
        emoji = "✅" if pnl >= 0 else "❌"
        self.enviar(
            f"<b>OPERACION CERRADA</b> {emoji}\n"
            f"Tipo: {tipo}\n"
            f"Precio cierre: {precio_cierre:.2f}\n"
            f"P&amp;L: {pnl:.2f} USD\n"
            f"Motivo: {motivo}\n"
            f"Balance: {balance:.2f} USD"
        )

    def reporte_diario(self, stats):
        """stats: dict con metricas del dia."""
        self.enviar(
            f"<b>REPORTE DIARIO</b> ({stats['fecha']})\n"
            f"Operaciones: {stats['total']}\n"
            f"Ganadoras: {stats['ganadoras']}\n"
            f"Perdedoras: {stats['perdedoras']}\n"
            f"P&amp;L del dia: {stats['pnl']:.2f} USD\n"
            f"Win rate: {stats['win_rate']:.2f}%\n"
            f"Drawdown: {stats['drawdown']:.2f}%"
        )
