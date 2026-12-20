#!/usr/bin/env python3
"""Run every panel query of our dashboards against the live Prometheus. A dashboard with a typo draws an empty graph and nobody
notices until the incident; this makes that a test failure. Needs a running cluster with traffic."""
import json
import pathlib
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
SUBS = {"$service": "obsdemo", "$__rate_interval": "2m"}


def query(expr: str):
    path = ("/api/v1/namespaces/monitoring/services/kps-prometheus:9090/proxy/api/v1/query?query="
            + urllib.parse.quote(expr))
    out = subprocess.run(["kubectl", "get", "--raw", path], capture_output=True, text=True, check=False)
    if out.returncode != 0:
        return None, out.stderr.strip()[:200]
    body = json.loads(out.stdout)
    return (body["data"]["result"] if body["status"] == "success" else None), body.get("error", "")


def main() -> int:
    bad = checked = 0
    for path in sorted((ROOT / "deploy/manifests/dashboards").glob("*.json")):
        for panel in json.loads(path.read_text())["panels"]:
            if panel["datasource"]["type"] != "prometheus":
                continue
            for tgt in panel["targets"]:
                expr = tgt["expr"]
                for k, v in SUBS.items():
                    expr = expr.replace(k, v)
                result, err = query(expr)
                checked += 1
                if result is None:
                    print(f"FAIL {path.name} / {panel['title']}: query error: {err}")
                    bad += 1
                elif not result:
                    print(f"FAIL {path.name} / {panel['title']}: returns no data")
                    bad += 1
                else:
                    print(f"  ok  {path.name} / {panel['title']} ({len(result)} series)")
    print(f"{checked} queries, {bad} failing")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
