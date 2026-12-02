#!/usr/bin/env python3
"""
ZanCheck Live Auto-Sync Relay Server v4.0
Supports:
- /w/<sid> & /m/<sid> : Dynamic bootstrapper scripts
- POST /api/ping/<sid>: Instant (<100ms) agent-started handshake so UI knows 1-click protocol succeeded
- POST /api/sync/<sid>: Hardware JSON upload
- GET  /api/sync/<sid>: Browser poll returning {ready, started, report}
"""

import json
import os
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
HOST = os.environ.get("ZAN_HOST", "127.0.0.1")
PORT = int(os.environ.get("ZAN_PORT", "8791"))
PUBLIC_ORIGIN = os.environ.get("ZAN_ORIGIN", "https://zancheck.zandev.id")

SID_RE = re.compile(r"^[A-Za-z0-9_-]{3,24}$")
TTL_SECONDS = 600
MAX_SESSIONS = 500
MAX_BODY_BYTES = 98304

_lock = threading.Lock()
_sessions = {}


def _cleanup_locked(now: float) -> None:
    expired = [k for k, v in _sessions.items() if now - v["ts"] > TTL_SECONDS]
    for k in expired:
        _sessions.pop(k, None)
    while len(_sessions) >= MAX_SESSIONS:
        oldest_key = min(_sessions, key=lambda k: _sessions[k]["ts"])
        _sessions.pop(oldest_key, None)


class ZanSyncHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _send(self, code: int, body: bytes, content_type: str = "application/json; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self._send(204, b"")

    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/")

        if path == "/api/health":
            self._send(200, b'{"status":"ok","version":"4.0"}')
            return

        if path.startswith("/w/"):
            raw_sid = path[3:]
            if not SID_RE.match(raw_sid):
                self._send(400, b"Invalid session ID", "text/plain; charset=utf-8")
                return
            sid = raw_sid.upper()
            ps_path = os.path.join(BASE_DIR, "agent-windows.ps1")
            with open(ps_path, "r", encoding="utf-8") as f:
                script = f.read()
            sync_url = f"{PUBLIC_ORIGIN}/api/sync/{sid}"
            header = f"$ZanSessionId = '{sid}'\r\n$ZanSyncUrl = '{sync_url}'\r\n"
            # Place variable assignments after param(...) block if present
            if script.lstrip().startswith("#") or "param(" in script[:250]:
                script = re.sub(
                    r"(param\([^\)]*\))",
                    r"\1\r\n" + header.replace("\\", "\\\\"),
                    script,
                    count=1,
                )
                out_script = script
            else:
                out_script = header + script
            self._send(200, out_script.encode("utf-8"), "text/plain; charset=utf-8")
            return

        if path.startswith("/m/"):
            raw_sid = path[3:]
            if not SID_RE.match(raw_sid):
                self._send(400, b"Invalid session ID", "text/plain; charset=utf-8")
                return
            sid = raw_sid.upper()
            sh_path = os.path.join(BASE_DIR, "agent-mac.sh")
            with open(sh_path, "r", encoding="utf-8") as f:
                script = f.read().replace("\r\n", "\n")
            sync_url = f"{PUBLIC_ORIGIN}/api/sync/{sid}"
            ping_url = f"{PUBLIC_ORIGIN}/api/ping/{sid}"
            inject = (
                f'#!/bin/bash\nZAN_SESSION_ID="{sid}"\n'
                f'ZAN_SYNC_URL="{sync_url}"\n'
                f'curl -fsS -X POST "{ping_url}" -d "{{}}" >/dev/null 2>&1 &\n'
            )
            if script.startswith("#!/bin/bash"):
                script = inject + script[len("#!/bin/bash"):].lstrip("\n")
            else:
                script = inject + script
            self._send(200, script.encode("utf-8"), "text/plain; charset=utf-8")
            return

        if path.startswith("/api/sync/"):
            raw_sid = path[len("/api/sync/"):]
            if not SID_RE.match(raw_sid):
                self._send(400, b'{"error":"invalid_sid"}')
                return
            sid = raw_sid.upper()
            now = time.time()
            with _lock:
                _cleanup_locked(now)
                entry = _sessions.get(sid)
                if not entry:
                    self._send(200, b'{"ready":false,"started":false}')
                    return
                if entry.get("data") is None:
                    self._send(200, b'{"ready":false,"started":true}')
                    return
                payload = json.dumps({"ready": True, "started": True, "report": entry["data"]}).encode("utf-8")
            self._send(200, payload)
            return

        self._send(404, b'{"error":"not_found"}')

    def do_POST(self):
        path = self.path.split("?", 1)[0].rstrip("/")

        # Instant agent-started ping (<100ms)
        if path.startswith("/api/ping/"):
            raw_sid = path[len("/api/ping/"):]
            if not SID_RE.match(raw_sid):
                self._send(400, b'{"error":"invalid_sid"}')
                return
            sid = raw_sid.upper()
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if length > 0:
                    self.rfile.read(min(length, 1024))
            except Exception:
                pass
            now = time.time()
            with _lock:
                _cleanup_locked(now)
                if sid not in _sessions:
                    _sessions[sid] = {"started": True, "data": None, "ts": now}
                else:
                    _sessions[sid]["started"] = True
            self._send(200, b'{"ok":true}')
            return

        if not path.startswith("/api/sync/"):
            self._send(404, b'{"error":"not_found"}')
            return

        raw_sid = path[len("/api/sync/"):]
        if not SID_RE.match(raw_sid):
            self._send(400, b'{"error":"invalid_sid"}')
            return
        sid = raw_sid.upper()

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0

        if length <= 0 or length > MAX_BODY_BYTES:
            self._send(413, b'{"error":"payload_size"}')
            return

        raw = self.rfile.read(length)
        try:
            parsed = json.loads(raw.decode("utf-8-sig"))
            if not isinstance(parsed, dict):
                raise ValueError("JSON root must be object")
        except Exception:
            self._send(400, b'{"error":"invalid_json"}')
            return

        now = time.time()
        with _lock:
            _cleanup_locked(now)
            _sessions[sid] = {"started": True, "data": parsed, "ts": now}

        self._send(200, b'{"ok":true}')


if __name__ == "__main__":
    server = ThreadingHTTPServer((HOST, PORT), ZanSyncHandler)
    print(f"ZanCheck Sync Relay v4.0 listening on http://{HOST}:{PORT}")
    server.serve_forever()
