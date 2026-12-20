#!/usr/bin/env python3
"""Generate the Grafana dashboards as JSON. Dashboards as code: the JSON in git is the output of this file.

  RED per service   Rate, Errors, Duration for one service (variable: service), plus its logs with trace links
  SLO               error budget remaining and burn rate for each SLO

USE (Utilization, Saturation, Errors) per node comes from kube-prometheus-stack's own "Node Exporter / USE Method"
dashboards, which are enabled in the Helm values.

  python scripts/gen-dashboards.py          rewrite the files
  python scripts/gen-dashboards.py --check  fail if they are stale
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "deploy/manifests/dashboards"
PROM = {"type": "prometheus", "uid": "prometheus"}
LOKI = {"type": "loki", "uid": "loki"}


def target(expr, legend="", ref="A"):
    return {"datasource": PROM, "expr": expr, "legendFormat": legend, "refId": ref}


def panel(pid, title, exprs, x, y, w=12, h=8, unit="short", kind="timeseries", desc="", extra=None):
    p = {
        "id": pid,
        "title": title,
        "description": desc,
        "type": kind,
        "datasource": PROM,
        "gridPos": {"x": x, "y": y, "w": w, "h": h},
        "fieldConfig": {"defaults": {"unit": unit}, "overrides": []},
        "targets": [target(e, legend, chr(65 + i)) for i, (e, legend) in enumerate(exprs)],
    }
    if extra:
        p.update(extra)
    return p


def dashboard(uid, title, panels, variables=()):
    return {
        "uid": uid,
        "title": title,
        "tags": ["generated", "obsdemo"],
        "schemaVersion": 39,
        "version": 1,
        "refresh": "10s",
        "time": {"from": "now-30m", "to": "now"},
        "templating": {"list": list(variables)},
        "panels": panels,
    }


SERVICE_VAR = {
    "name": "service",
    "type": "query",
    "datasource": PROM,
    "query": {"query": "label_values(http_requests_total, service)", "refId": "svc"},
    "refresh": 2,
    "current": {"text": "obsdemo", "value": "obsdemo"},
}
SEL = 'service="$service"'


def red():
    panels = [
        panel(1, "Rate: requests per second by route",
              [(f"sum by (route) (rate(http_requests_total{{{SEL}}}[$__rate_interval]))", "{{route}}")],
              0, 0, unit="reqps", desc="RED: Rate. One series per route TEMPLATE, never per URL."),
        panel(2, "Errors: share of requests that are 5xx",
              [(f'(sum(rate(http_requests_total{{{SEL},status_code=~"5.."}}[$__rate_interval])) or vector(0)) / sum(rate(http_requests_total{{{SEL}}}[$__rate_interval]))', "5xx ratio")],
              12, 0, unit="percentunit", desc="RED: Errors. The availability SLO objective is 99.5%, so 0.5% is the budget."),
        panel(3, "Duration: p50 / p95 / p99",
              [(f"histogram_quantile({q}, sum by (le) (rate(http_request_duration_seconds_bucket{{{SEL}}}[$__rate_interval])))", f"p{int(q * 100)}")
               for q in (0.5, 0.95, 0.99)],
              0, 8, unit="s", desc="RED: Duration. The latency SLO is 95% of requests under 300 ms."),
        panel(4, "Requests slower than 300 ms",
              [(f'1 - sum(rate(http_request_duration_seconds_bucket{{{SEL},le="0.3"}}[$__rate_interval])) / sum(rate(http_request_duration_seconds_count{{{SEL}}}[$__rate_interval]))', "slow share")],
              12, 8, unit="percentunit", desc="The latency SLO's error ratio. 5% is the budget."),
        panel(5, "Pods being scraped (up)",
              [(f'sum(up{{job="$service"}})', "targets up")], 0, 16, w=6, h=4, kind="stat",
              desc="0 means no pod is answering, or the scrape is being rejected (sample limit)."),
        panel(6, "Series this service exposes",
              [(f'count({{__name__=~"http_.*|obsdemo_.*", service="$service"}}) or vector(0)', "series")],
              6, 16, w=6, h=4, kind="stat", desc="A sudden jump means an unbounded label: see the cardinality runbook."),
    ]
    logs = {
        "id": 7, "title": "Logs (click trace_id to open the trace)", "type": "logs", "datasource": LOKI,
        "gridPos": {"x": 0, "y": 20, "w": 24, "h": 10},
        "options": {"showTime": True, "wrapLogMessage": False, "enableLogDetails": True},
        "targets": [{"datasource": LOKI, "expr": '{service_name="$service"}', "refId": "A", "queryType": "range"}],
    }
    return dashboard("obs-red", "RED: service", panels + [logs], [SERVICE_VAR])


def slo():
    panels = []
    for i, name in enumerate(("availability", "latency")):
        sel = f'sloth_service="$service", sloth_slo="{name}"'
        y = i * 8
        panels.append(panel(10 + i * 3, f"{name}: error budget remaining (30 d window)",
                            [(f"slo:period_error_budget_remaining:ratio{{{sel}}}", "remaining")], 0, y,
                            w=8, unit="percentunit", kind="gauge",
                            desc="1.0 = untouched budget, 0 = spent, negative = SLO breached for the period."))
        panels.append(panel(11 + i * 3, f"{name}: current burn rate",
                            [(f"slo:current_burn_rate:ratio{{{sel}}}", "burn rate")], 8, y, w=8,
                            desc="1 = burning exactly as fast as the budget allows. Page at 14.4 (5m and 1h windows)."))
        panels.append(panel(12 + i * 3, f"{name}: SLI error ratio, 5m and 1h",
                            [(f"slo:sli_error:ratio_rate5m{{{sel}}}", "5m"), (f"slo:sli_error:ratio_rate1h{{{sel}}}", "1h")],
                            16, y, w=8, unit="percentunit"))
    return dashboard("obs-slo", "SLO: error budgets", panels, [dict(SERVICE_VAR, query={"query": "label_values(slo:sli_error:ratio_rate5m, sloth_service)", "refId": "svc"})])


def build():
    return {"red-service.json": red(), "slo-overview.json": slo()}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    stale = False
    for name, doc in build().items():
        text = json.dumps(doc, indent=2, sort_keys=True) + "\n"
        path = OUT / name
        if "--check" in sys.argv:
            if not path.exists() or path.read_text() != text:
                print(f"{path.relative_to(ROOT)} is stale: run `make dashboards`", file=sys.stderr)
                stale = True
        else:
            path.write_text(text)
            print(f"wrote {path.relative_to(ROOT)}")
    sys.exit(1 if stale else 0)


if __name__ == "__main__":
    main()
