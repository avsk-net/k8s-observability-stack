import json
import logging

from fastapi.testclient import TestClient

from obsdemo import alertsink, loadgen
from obsdemo.api import app
from obsdemo.telemetry import JsonFormatter

client = TestClient(app)


def metric(name: str, **labels) -> float:
    for line in client.get("/metrics").text.splitlines():
        if line.startswith(name + "{") and all(f'{k}="{v}"' in line for k, v in labels.items()):
            return float(line.rsplit(" ", 1)[1])
    return 0.0


def test_item_ok_and_counted_by_route_template():
    before = metric("http_requests_total", route="/items/{item_id}", status_code="200")
    assert client.get("/items/42").status_code == 200
    assert client.get("/items/43").status_code == 200
    # two different ids, ONE series: the label is the template, not the path
    assert metric("http_requests_total", route="/items/{item_id}", status_code="200") == before + 2


def test_injected_failure_is_a_500_and_counted():
    before = metric("http_requests_total", route="/items/{item_id}", status_code="500")
    assert client.get("/items/1?fail=1").status_code == 500
    assert metric("http_requests_total", route="/items/{item_id}", status_code="500") == before + 1


def test_injected_delay_lands_in_the_histogram():
    client.get("/items/1?delay_ms=120")
    assert metric("http_request_duration_seconds_bucket", route="/items/{item_id}", le="0.05") < metric(
        "http_request_duration_seconds_bucket", route="/items/{item_id}", le="0.2"
    )


def test_health_and_metrics_are_not_measured():
    client.get("/healthz")
    assert metric("http_requests_total", route="/healthz") == 0.0
    assert metric("http_requests_total", route="/metrics") == 0.0


def test_unmatched_paths_share_one_series():
    for i in range(5):
        client.get(f"/nope/{i}")
    assert metric("http_requests_total", route="unmatched", status_code="404") == 5.0


def test_tenant_label_is_the_cardinality_drill_hook():
    client.get("/checkout?tenant=acme")
    client.get("/checkout?tenant=globex")
    assert metric("obsdemo_tenant_requests_total", tenant_id="acme") == 1.0
    assert metric("obsdemo_tenant_requests_total", tenant_id="globex") == 1.0


def test_log_line_is_json_and_carries_trace_ids():
    from opentelemetry import trace
    from opentelemetry.sdk.trace import TracerProvider

    tracer = TracerProvider().get_tracer("t")
    with tracer.start_as_current_span("x"):
        rec = logging.LogRecord("obsdemo", logging.INFO, __file__, 1, "request", None, None)
        doc = json.loads(JsonFormatter().format(rec))
    assert len(doc["trace_id"]) == 32 and len(doc["span_id"]) == 16
    assert trace.get_current_span().get_span_context().is_valid is False  # span ended


def test_loadgen_updates_only_known_keys():
    loadgen.CONFIG.update({"rps": 20.0})
    assert set(loadgen.CONFIG) == {"rps", "fail", "delay_ms", "tenants"}


def test_alertsink_remembers_receiver_and_runbook():
    alertsink.RECEIVED.clear()

    class Fake:
        pass

    payload = {"alerts": [{"status": "firing", "labels": {"alertname": "A", "severity": "page"},
                           "annotations": {"runbook_url": "https://x/y.md"}}]}
    handler = alertsink.Sink.__new__(alertsink.Sink)
    sent = {}
    handler._send = lambda code, body: sent.update(code=code, body=body)
    handler.path = "/page"
    handler.headers = {"Content-Length": str(len(json.dumps(payload)))}
    import io
    handler.rfile = io.BytesIO(json.dumps(payload).encode())
    handler.do_POST()
    assert alertsink.RECEIVED[0]["receiver"] == "page"
    assert alertsink.RECEIVED[0]["runbook_url"] == "https://x/y.md"
