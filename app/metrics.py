"""INF 345 Week 12 - Prometheus metrics and JSON logs for the FastAPI notes service.

In app/main.py, right after app = FastAPI(...):

    from app.metrics import add_metrics
    add_metrics(app)

Then GET /metrics answers in the Prometheus text format.
"""
import json
import sys
import threading
import time

from fastapi import Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

# BLANK 1 - a Counter: "how many requests were served" only ever goes up.
REQUESTS = Counter("http_requests_total", "Requests served, by method, route and status code.",
                   ["method", "route", "code"])

# BLANK 2 - a Histogram: each duration is sorted into buckets, so a percentile (p95) can be
# computed later and added up across Pods. An average would hide the one slow request.
DURATION = Histogram("http_request_duration_seconds", "Time to answer a request, in seconds.",
                     ["method", "route"])

_LOG_LOCK = threading.Lock()


class MetricsMiddleware:
    """Plain ASGI middleware: counts and times every HTTP request."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        start = time.perf_counter()
        status = {"code": 500}

        async def send_wrapper(message):
            if message["type"] == "http.response.start":
                status["code"] = message["status"]
            await send(message)

        try:
            await self.app(scope, receive, send_wrapper)
        finally:
            seconds = time.perf_counter() - start
            # BLANK 3 - the route TEMPLATE FastAPI matched ("/notes/{note_id}"), never the raw
            # URL ("/notes/42"): one label value per URL would create one time series per URL.
            matched = scope.get("route")
            route = getattr(matched, "path", None) or "unmatched"
            method = scope["method"]
            REQUESTS.labels(method, route, str(status["code"])).inc()
            DURATION.labels(method, route).observe(seconds)
            # One JSON object per line on stdout: `kubectl logs ... | jq` and Loki can read it.
            line = json.dumps({"level": "info", "msg": "request", "method": method,
                               "route": route, "status": status["code"],
                               "duration_s": round(seconds, 4)})
            with _LOG_LOCK:
                sys.stdout.write(line + "\n")
                sys.stdout.flush()


def add_metrics(app):
    app.add_middleware(MetricsMiddleware)

    @app.get("/metrics", include_in_schema=False)
    def metrics():
        return Response(generate_latest(), headers={"Content-Type": CONTENT_TYPE_LATEST})
