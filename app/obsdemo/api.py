"""The demo service. Two real routes, a health check, and faults that a load generator asks for per request."""
from __future__ import annotations

import asyncio
import random
import time

from fastapi import FastAPI, HTTPException, Request, Response
from opentelemetry import trace
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from . import telemetry

log = telemetry.setup_logging()
telemetry.setup_tracing()
tracer = trace.get_tracer("obsdemo")
app = FastAPI(title="obsdemo")
FastAPIInstrumentor.instrument_app(app, excluded_urls="metrics,healthz")


def _clamp(value: float, low: float, high: float) -> float:
    return max(low, min(high, value))


@app.middleware("http")
async def red_metrics(request: Request, call_next):
    start = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    except HTTPException as exc:  # pragma: no cover - FastAPI converts these before the middleware sees them
        status = exc.status_code
        raise
    finally:
        route = request.scope.get("route")
        template = getattr(route, "path", "unmatched")  # template, never the raw path
        if template not in ("/metrics", "/healthz"):
            elapsed = time.perf_counter() - start
            telemetry.REQUESTS.labels(telemetry.SERVICE, template, request.method, str(status)).inc()
            telemetry.LATENCY.labels(telemetry.SERVICE, template, request.method).observe(elapsed)
            log.info(
                "request",
                extra={"route": template, "status_code": status, "duration_ms": round(elapsed * 1000, 1)},
            )


async def _inject(fail: float, delay_ms: float) -> None:
    """Faults come from the CALLER (query parameters), so a drill needs no pod restart and no shared state."""
    if delay_ms > 0:
        await asyncio.sleep(_clamp(delay_ms, 0, 5000) / 1000)
    if fail > 0 and random.random() < _clamp(fail, 0, 1):
        log.error("injected failure", extra={"status_code": 500})
        raise HTTPException(status_code=500, detail="injected failure")


@app.get("/items/{item_id}")
async def get_item(item_id: int, fail: float = 0.0, delay_ms: float = 0.0):
    await _inject(fail, delay_ms)
    return {"id": item_id, "name": f"item-{item_id}"}


@app.get("/checkout")
async def checkout(fail: float = 0.0, delay_ms: float = 0.0, tenant: str | None = None):
    with tracer.start_as_current_span("reserve-stock"):
        await asyncio.sleep(random.uniform(0.005, 0.02))
    with tracer.start_as_current_span("charge-payment"):
        await asyncio.sleep(random.uniform(0.01, 0.04))
        await _inject(fail, delay_ms)
    if tenant:  # only the cardinality drill sends this
        telemetry.TENANT_REQUESTS.labels(tenant).inc()
    return {"status": "paid"}


@app.get("/healthz")
async def healthz():
    return {"ok": True}


@app.get("/metrics")
async def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
