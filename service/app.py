"""Tiny HTTP service: GET / -> app/version/pod, GET /healthz -> 200.

APP_NAME / VERSION come from environment variables. If a ConfigMap volume is
mounted at CONFIG_DIR, a file with the same name takes precedence and is read
on every request, so a patched ConfigMap is reflected without a pod restart.
"""
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONFIG_DIR = os.environ.get("CONFIG_DIR", "/etc/app-config")
PORT = int(os.environ.get("PORT", "8080"))


def setting(name: str, default: str) -> str:
    try:
        with open(os.path.join(CONFIG_DIR, name), encoding="utf-8") as fh:
            value = fh.read().strip()
            if value:
                return value
    except OSError:
        pass
    return os.environ.get(name, default)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        path = self.path.split("?", 1)[0]
        if path == "/healthz":
            self._send(200, {"status": "ok"})
        elif path == "/":
            self._send(200, {
                "app": setting("APP_NAME", "unset"),
                "version": setting("VERSION", "unset"),
                "pod": socket.gethostname(),
            })
        else:
            self._send(404, {"error": "not found"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
