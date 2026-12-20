#!/usr/bin/env python3
"""Small query helper for the scripts: talks to Prometheus, Alertmanager, Loki, Tempo and the alert sink through the
Kubernetes API server proxy (no port-forwards, nothing listening on the host).

  obsq.py prom '<promql>'                    first value, empty if no result
  obsq.py alerts                             "name/severity" of every ACTIVE alert in Alertmanager
  obsq.py sink <receiver> <alert> <status>   exit 0 if the sink received that alert/status on that receiver
  obsq.py sink-count <receiver>              number of notifications the receiver got
  obsq.py loki-trace-id                      a trace_id taken from a recent obsdemo log line (exit 1 if none)
  obsq.py tempo-has <trace_id>               exit 0 if Tempo has that trace with obsdemo spans
  obsq.py grafana <path>                     GET a Grafana API path (admin password from .lab/, via a short port-forward)
"""
import base64
import json
import pathlib
import re
import socket
import subprocess
import sys
import time
import urllib.parse
import urllib.request


def raw(path: str) -> str:
    out = subprocess.run(["kubectl", "get", "--raw", path], capture_output=True, text=True, check=False)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip()[:300])
    return out.stdout


def svc(ns: str, name_port: str, path: str) -> str:
    return raw(f"/api/v1/namespaces/{ns}/services/{name_port}/proxy{path}")


def grafana_get(path: str) -> str:
    """The Grafana image has no shell to exec into and the API proxy cannot add basic auth, so port-forward briefly."""
    password = (pathlib.Path(__file__).resolve().parent.parent / ".lab/grafana-password").read_text().strip()
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    fwd = subprocess.Popen(["kubectl", "-n", "monitoring", "port-forward", "svc/kps-grafana", f"{port}:80"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(40):
            try:
                socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
                break
            except OSError:
                time.sleep(0.5)
        req = urllib.request.Request(f"http://127.0.0.1:{port}{path}")
        req.add_header("Authorization", "Basic " + base64.b64encode(f"admin:{password}".encode()).decode())
        return urllib.request.urlopen(req, timeout=20).read().decode()  # noqa: S310 - localhost only
    finally:
        fwd.terminate()
        fwd.wait(timeout=10)


def sink_entries(receiver: str):
    out = subprocess.run(
        ["kubectl", "-n", "monitoring", "exec", "deploy/alert-sink", "--", "python", "-c",
         "import urllib.request,sys;print(urllib.request.urlopen(sys.argv[1]).read().decode())",
         f"http://localhost:8080/received?receiver={receiver}"],
        capture_output=True, text=True, check=False)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip()[:300])
    return json.loads(out.stdout)


def main(argv: list[str]) -> int:
    cmd = argv[0] if argv else ""
    if cmd == "prom":
        body = json.loads(svc("monitoring", "kps-prometheus:9090", "/api/v1/query?query=" + urllib.parse.quote(argv[1])))
        res = body["data"]["result"]
        print(res[0]["value"][1] if res else "")
    elif cmd == "alerts":
        alerts = json.loads(svc("monitoring", "kps-alertmanager:9093",
                                "/api/v2/alerts?active=true&silenced=false&inhibited=false"))
        print("\n".join(sorted({f'{a["labels"]["alertname"]}/{a["labels"].get("severity", "-")}' for a in alerts})))
    elif cmd == "sink":
        receiver, alert, status = argv[1:4]
        return 0 if any(e["alertname"] == alert and e["status"] == status for e in sink_entries(receiver)) else 1
    elif cmd == "sink-count":
        print(len(sink_entries(argv[1])))
    elif cmd == "loki-trace-id":
        # The NEWEST line from the last two minutes: streams of pods that were replaced hours ago also match, and Tempo
        # (which keeps traces for an hour) no longer has their traces.
        q = urllib.parse.quote('{service_name="obsdemo"} |= "trace_id"')
        start = int((time.time() - 120) * 1e9)
        body = json.loads(svc("monitoring", "loki:3100", f"/loki/api/v1/query_range?limit=50&start={start}&query={q}"))
        lines = sorted((int(ts), line) for stream in body["data"]["result"] for ts, line in stream["values"])
        for _, line in reversed(lines):
            m = re.search(r'"trace_id":"([0-9a-f]{32})"', line)
            if m:
                print(m.group(1))
                return 0
        return 1
    elif cmd == "tempo-has":
        try:
            return 0 if "obsdemo" in svc("monitoring", "tempo:3200", f"/api/traces/{argv[1]}") else 1
        except RuntimeError:
            return 1
    elif cmd == "grafana":
        print(grafana_get(argv[1]))
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except RuntimeError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
