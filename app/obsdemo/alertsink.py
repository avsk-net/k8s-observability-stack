"""A stand-in for Telegram/Slack: receives Alertmanager webhooks and lets a test read them back.

POST /<receiver>   Alertmanager webhook (the path names the receiver, so routing can be asserted)
GET  /received     everything received so far, newest last
GET  /received?receiver=page
DELETE /received   forget everything (tests start from a clean slate)
"""
from __future__ import annotations

import json
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

RECEIVED: list[dict] = []


class Sink(BaseHTTPRequestHandler):
    def _send(self, code: int, body) -> None:
        raw = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self) -> None:  # noqa: N802
        receiver = urlparse(self.path).path.strip("/") or "default"
        length = int(self.headers.get("Content-Length", "0"))
        try:
            payload = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            self._send(400, {"error": "not json"})
            return
        for alert in payload.get("alerts", []):
            entry = {
                "at": time.strftime("%H:%M:%S"),
                "receiver": receiver,
                "status": alert.get("status"),
                "alertname": alert.get("labels", {}).get("alertname"),
                "severity": alert.get("labels", {}).get("severity"),
                "labels": alert.get("labels", {}),
                "runbook_url": alert.get("annotations", {}).get("runbook_url"),
            }
            RECEIVED.append(entry)
            print(json.dumps(entry), file=sys.stdout, flush=True)
        self._send(200, {"ok": True})

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path != "/received":
            self._send(404, {"error": "not found"})
            return
        receiver = parse_qs(parsed.query).get("receiver", [None])[0]
        self._send(200, [e for e in RECEIVED if receiver in (None, e["receiver"])])

    def do_DELETE(self) -> None:  # noqa: N802
        RECEIVED.clear()
        self._send(200, {"ok": True})

    def log_message(self, *args) -> None:
        pass


def main() -> None:
    HTTPServer(("0.0.0.0", 8080), Sink).serve_forever()  # noqa: S104 - in-cluster receiver


if __name__ == "__main__":
    main()
