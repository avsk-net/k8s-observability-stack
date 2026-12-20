"""Metrics, JSON logs with trace ids, and OpenTelemetry tracing, in one place."""
from __future__ import annotations

import json
import logging
import os
import sys
import time

from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from prometheus_client import Counter, Histogram

SERVICE = os.environ.get("SERVICE_NAME", "obsdemo")

# RED metrics. `route` is the route TEMPLATE (/items/{item_id}), never the raw path, so cardinality is bounded.
REQUESTS = Counter("http_requests_total", "HTTP requests", ["service", "route", "method", "status_code"])
LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request duration",
    ["service", "route", "method"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.2, 0.3, 0.5, 1.0, 2.5, 5.0),
)
# Deliberately UNBOUNDED label, used only by the cardinality drill (see docs/runbooks/cardinality-explosion.md).
TENANT_REQUESTS = Counter("obsdemo_tenant_requests_total", "Requests per tenant (drill only)", ["tenant_id"])


class JsonFormatter(logging.Formatter):
    """One JSON object per line; carries trace_id/span_id so Grafana can jump from a log line to its trace."""

    def format(self, record: logging.LogRecord) -> str:
        span = trace.get_current_span().get_span_context()
        doc = {
            "ts": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(record.created)),
            "level": record.levelname,
            "service": SERVICE,
            "msg": record.getMessage(),
        }
        if span.is_valid:
            doc["trace_id"] = format(span.trace_id, "032x")
            doc["span_id"] = format(span.span_id, "016x")
        for key in ("route", "status_code", "duration_ms"):
            if hasattr(record, key):
                doc[key] = getattr(record, key)
        return json.dumps(doc, separators=(",", ":"))


def setup_logging() -> logging.Logger:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter())
    log = logging.getLogger("obsdemo")
    log.handlers[:] = [handler]
    log.setLevel(logging.INFO)
    log.propagate = False
    return log


def setup_tracing() -> None:
    """Export spans to the OTel Collector. With no endpoint configured, tracing stays a no-op (unit tests)."""
    endpoint = os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT")
    if not endpoint:
        return
    provider = TracerProvider(resource=Resource.create({"service.name": SERVICE}))
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(endpoint=endpoint.rstrip("/") + "/v1/traces")))
    trace.set_tracer_provider(provider)
