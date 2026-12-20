#!/usr/bin/env python3
"""Pont Alertmanager → Matrix.

Alertmanager n'a pas de récepteur Matrix : il poste son JSON sur /alert de ce service, qui le
traduit en un message lisible et l'envoie par l'API Client-Server de Matrix, sous l'identité d'un
compte bot.

Variables d'environnement :
  MATRIX_HOMESERVER  https://matrix.example.org
  MATRIX_TOKEN       jeton d'accès du bot (Element → réglages → aide → jeton d'accès)
  MATRIX_ROOM        identifiant du salon, !abcdef:example.org (le bot doit y être invité)
  BRIDGE_PORT        8099 par défaut

Sans jeton, le service reste debout et se contente d'écrire le message dans sa sortie : la chaîne
complète (Prometheus → Alertmanager → pont) se vérifie donc avant d'avoir les identifiants.
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOMESERVER = os.environ.get("MATRIX_HOMESERVER", "").rstrip("/")
TOKEN = os.environ.get("MATRIX_TOKEN", "")
ROOM = os.environ.get("MATRIX_ROOM", "")
PORT = int(os.environ.get("BRIDGE_PORT", "8099"))

SEVERITY_ICON = {"critical": "\U0001F534", "warning": "\U0001F7E0", "info": "\U0001F535"}

# Compteurs exposés sur /metrics : c'est ce que Prometheus scrape pour surveiller le pont lui-même.
STATS = {"notifications": 0, "sent": 0, "failed": 0, "last_success": 0, "last_failure": 0}
STATUS_ICON = {"firing": "\U0001F525", "resolved": "\u2705"}


def log(message):
    print(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {message}", flush=True)


def render(payload):
    """Construit le texte Matrix à partir du JSON d'Alertmanager."""
    alerts = payload.get("alerts", [])
    common = payload.get("commonLabels", {})
    status = payload.get("status", "firing")
    icon = STATUS_ICON.get(status, "")
    verb = "en cours" if status == "firing" else "résolues"

    lines = [f"{icon} **NYX** — {len(alerts)} alerte(s) {verb}"]
    if common.get("cluster"):
        lines[0] += f" ({common['cluster']})"

    for a in alerts:
        labels = a.get("labels", {})
        annotations = a.get("annotations", {})
        sev = labels.get("severity", "info")
        lines.append("")
        lines.append(f"{SEVERITY_ICON.get(sev, '•')} **{labels.get('alertname', '?')}** "
                     f"— {annotations.get('summary', '').strip()}")
        description = annotations.get("description", "").strip()
        if description:
            lines.append(f"    {description}")
        facts = []
        if a.get("startsAt"):
            facts.append(f"depuis {a['startsAt'][11:19]}Z")
        if labels.get("instance"):
            facts.append(labels["instance"])
        if labels.get("name"):
            facts.append(labels["name"])
        if facts:
            lines.append(f"    _{' · '.join(facts)}_")
    return "\n".join(lines)


def html(text):
    """Version HTML minimale pour que Matrix applique le gras et l'italique."""
    escaped = (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))
    out = []
    for line in escaped.split("\n"):
        line = line.replace("**", "\x00")
        parts = line.split("\x00")
        line = "".join(f"<strong>{p}</strong>" if i % 2 else p for i, p in enumerate(parts))
        underscores = line.split("_")
        if len(underscores) > 1:
            line = "".join(f"<em>{p}</em>" if i % 2 else p for i, p in enumerate(underscores))
        out.append(line + "<br/>")
    return "".join(out)


def send_matrix(text):
    if not (HOMESERVER and TOKEN and ROOM):
        log("identifiants Matrix absents — message non envoyé :\n" + text)
        return {"sent": False, "reason": "missing credentials"}

    txn = str(int(time.time() * 1000))
    url = (f"{HOMESERVER}/_matrix/client/v3/rooms/{urllib.parse.quote(ROOM, safe='')}"
           f"/send/m.room.message/{txn}")
    body = json.dumps({
        "msgtype": "m.text",
        "body": text,
        "format": "org.matrix.custom.html",
        "formatted_body": html(text),
    }).encode()
    request = urllib.request.Request(url, data=body, method="PUT", headers={
        "Authorization": f"Bearer {TOKEN}",
        "Content-Type": "application/json",
    })
    with urllib.request.urlopen(request, timeout=15) as response:
        result = json.load(response)
    log(f"message publié dans {ROOM} — event {result.get('event_id')}")
    return {"sent": True, "event_id": result.get("event_id")}


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/health"):
            self._reply(200, {"status": "ok", "matrix_configured": bool(HOMESERVER and TOKEN and ROOM)})
        elif self.path.startswith("/metrics"):
            configured = 1 if (HOMESERVER and TOKEN and ROOM) else 0
            body = "\n".join([
                "# HELP matrix_bridge_up Le pont répond.",
                "# TYPE matrix_bridge_up gauge",
                "matrix_bridge_up 1",
                "# HELP matrix_bridge_configured 1 si les identifiants Matrix sont présents.",
                "# TYPE matrix_bridge_configured gauge",
                f"matrix_bridge_configured {configured}",
                "# HELP matrix_bridge_notifications_total Notifications reçues d'Alertmanager.",
                "# TYPE matrix_bridge_notifications_total counter",
                f"matrix_bridge_notifications_total {STATS['notifications']}",
                "# HELP matrix_bridge_sent_total Notifications publiées dans Matrix.",
                "# TYPE matrix_bridge_sent_total counter",
                f"matrix_bridge_sent_total {STATS['sent']}",
                "# HELP matrix_bridge_failed_total Notifications qui n'ont pas pu être publiées.",
                "# TYPE matrix_bridge_failed_total counter",
                f"matrix_bridge_failed_total {STATS['failed']}",
                "# HELP matrix_bridge_last_success_timestamp_seconds Date du dernier envoi réussi.",
                "# TYPE matrix_bridge_last_success_timestamp_seconds gauge",
                f"matrix_bridge_last_success_timestamp_seconds {STATS['last_success']}",
                "",
            ]).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self._reply(404, {"error": "not found"})

    def do_POST(self):
        if not self.path.startswith("/alert"):
            self._reply(404, {"error": "not found"})
            return
        length = int(self.headers.get("Content-Length") or 0)
        try:
            payload = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError:
            self._reply(400, {"error": "invalid json"})
            return

        text = render(payload)
        STATS["notifications"] += 1
        try:
            result = send_matrix(text)
            if result.get("sent"):
                STATS["sent"] += 1
                STATS["last_success"] = int(time.time())
            self._reply(200, result)
        except urllib.error.HTTPError as error:
            detail = error.read().decode()[:300]
            STATS["failed"] += 1
            STATS["last_failure"] = int(time.time())
            log(f"Matrix a refusé l'envoi : HTTP {error.code} {detail}")
            self._reply(502, {"error": f"matrix HTTP {error.code}", "detail": detail})
        except Exception as error:  # réseau, DNS, timeout
            STATS["failed"] += 1
            STATS["last_failure"] = int(time.time())
            log(f"envoi impossible : {type(error).__name__}: {error}")
            self._reply(502, {"error": str(error)})

    def log_message(self, format, *args):  # noqa: A002 — signature imposée par la classe de base
        log(f"{self.address_string()} {format % args}")


if __name__ == "__main__":
    log(f"pont Alertmanager → Matrix sur :{PORT} "
        f"({'configuré' if HOMESERVER and TOKEN and ROOM else 'sans identifiants'})")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
