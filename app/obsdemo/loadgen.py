"""Steady traffic with a control endpoint, so a drill can turn faults on and off without touching the service.

POST /config  {"rps": 20, "fail": 0.0, "delay_ms": 0, "tenants": 0}
  rps      requests per second
  fail     fraction of requests that ask the service to return 500
  delay_ms latency each request asks the service to add
  tenants  if > 0, every checkout carries a random tenant id from a pool of this size (cardinality drill)
"""
from __future__ import annotations

import json
import os
import random
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

TARGET = os.environ.get("TARGET", "http://obsdemo:8080")
CONFIG = {"rps": 20.0, "fail": 0.0, "delay_ms": 0.0, "tenants": 0}
LOCK = threading.Lock()


def one_request(cfg: dict) -> None:
    query = f"fail={cfg['fail']}&delay_ms={cfg['delay_ms']}"
    if random.random() < 0.3:
        url = f"{TARGET}/checkout?{query}"
        if cfg["tenants"] > 0:
            url += f"&tenant=t{random.randrange(int(cfg['tenants']))}"
    else:
        url = f"{TARGET}/items/{random.randrange(1000)}?{query}"
    try:
        urllib.request.urlopen(url, timeout=10).read()  # noqa: S310 - fixed in-cluster URL
    except Exception:  # noqa: BLE001 - errors are the point; the service records them
        pass


def traffic_loop() -> None:
    while True:
        with LOCK:
            cfg = dict(CONFIG)
        if cfg["rps"] <= 0:
            time.sleep(0.5)
            continue
        threading.Thread(target=one_request, args=(cfg,), daemon=True).start()
        time.sleep(1.0 / cfg["rps"])


class Control(BaseHTTPRequestHandler):
    def _send(self, code: int, body: dict) -> None:
        raw = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:  # noqa: N802
        with LOCK:
            self._send(200, dict(CONFIG))

    def do_POST(self) -> None:  # noqa: N802
        length = int(self.headers.get("Content-Length", "0"))
        try:
            update = json.loads(self.rfile.read(length) or b"{}")
            with LOCK:
                for key in CONFIG:
                    if key in update:
                        CONFIG[key] = float(update[key])
        except (ValueError, TypeError) as exc:
            self._send(400, {"error": str(exc)})
            return
        with LOCK:
            self._send(200, dict(CONFIG))

    def log_message(self, *args) -> None:  # silence the default access log
        pass


def main() -> None:
    threading.Thread(target=traffic_loop, daemon=True).start()
    HTTPServer(("0.0.0.0", 9000), Control).serve_forever()  # noqa: S104 - in-cluster control port


if __name__ == "__main__":
    main()
