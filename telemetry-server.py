#!/usr/bin/env python3
"""
ZanCheck Admin & Telemetry Server (127.0.0.1:8792)
Stores visitor device analytics and laptop inspection history in SQLite (WAL mode).
Protected by PBKDF2-HMAC-SHA256 authentication + HttpOnly session cookies.
"""

import datetime
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HOST = os.environ.get("ZAN_TELEM_HOST", "127.0.0.1")
PORT = int(os.environ.get("ZAN_TELEM_PORT", "8792"))
DB_DIR = os.environ.get("ZAN_DB_DIR", "/var/lib/zancheck")
if os.name == "nt" and not os.environ.get("ZAN_DB_DIR"):
    DB_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")

os.makedirs(DB_DIR, exist_ok=True)
DB_PATH = os.path.join(DB_DIR, "telemetry.db")

ADMIN_USER = os.environ.get("ZAN_ADMIN_USER", "astro")
ADMIN_SALT = os.environ.get("ZAN_ADMIN_SALT", "zancheck_v5_admin_salt_2026")
ADMIN_HASH = os.environ.get(
    "ZAN_ADMIN_HASH",
    "fd2a0e060cd00d6f699d10d1d48a0b0dc4f4fcaae438bc879333057a9b017765",
)

_db_lock = threading.Lock()
_sessions = {}  # token -> expiry_epoch
_login_attempts = {}  # ip -> [timestamps]


def now_wib_str() -> str:
    wib = datetime.timezone(datetime.timedelta(hours=7))
    return datetime.datetime.now(wib).strftime("%Y-%m-%d %H:%M:%S")


def today_wib_prefix() -> str:
    wib = datetime.timezone(datetime.timedelta(hours=7))
    return datetime.datetime.now(wib).strftime("%Y-%m-%d")


def init_db() -> None:
    with sqlite3.connect(DB_PATH) as conn:
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS visits (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                visitor_id TEXT,
                ip TEXT,
                country TEXT,
                os_browser TEXT,
                user_agent TEXT,
                screen TEXT,
                web_gpu TEXT,
                tz_lang TEXT,
                referrer TEXT,
                last_action TEXT,
                hit_count INTEGER DEFAULT 1
            )
            """
        )
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS inspections (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                created_at TEXT NOT NULL,
                visitor_id TEXT,
                ip TEXT,
                country TEXT,
                source TEXT,
                is_preset INTEGER DEFAULT 0,
                model TEXT,
                manufacturer TEXT,
                cpu TEXT,
                gpu TEXT,
                ram_str TEXT,
                storage_str TEXT,
                battery_health REAL,
                battery_cycles INTEGER,
                score INTEGER,
                verdict TEXT,
                ai_score INTEGER,
                ai_label TEXT,
                full_json TEXT
            )
            """
        )
        conn.execute("CREATE INDEX IF NOT EXISTS idx_visits_updated ON visits(updated_at DESC);")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_insp_created ON inspections(created_at DESC);")
        conn.commit()


def parse_ua_short(ua: str) -> str:
    if not ua:
        return "Unknown Device"
    os_part = "OS"
    if "Windows NT 10.0" in ua:
        os_part = "Windows 10/11"
    elif "Mac OS X" in ua or "Macintosh" in ua:
        os_part = "macOS"
    elif "Android" in ua:
        m = re.search(r"Android\s+([\d\.]+)", ua)
        os_part = f"Android {m.group(1)}" if m else "Android"
    elif "iPhone" in ua or "iPad" in ua:
        os_part = "iOS / iPadOS"
    elif "Linux" in ua:
        os_part = "Linux"

    br_part = "Browser"
    if "Edg/" in ua:
        br_part = "Edge"
    elif "OPR/" in ua or "Opera" in ua:
        br_part = "Opera"
    elif "Chrome/" in ua:
        br_part = "Chrome"
    elif "Firefox/" in ua:
        br_part = "Firefox"
    elif "Safari/" in ua:
        br_part = "Safari"
    return f"{os_part} · {br_part}"


def verify_password(username: str, password: str) -> bool:
    if username != ADMIN_USER:
        return False
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), ADMIN_SALT.encode("utf-8"), 200000).hex()
    return hmac.compare_digest(dk, ADMIN_HASH)


class TelemetryHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _client_ip(self) -> str:
        for hdr in ("CF-Connecting-IP", "X-Real-IP", "X-Forwarded-For"):
            val = self.headers.get(hdr)
            if val:
                return val.split(",")[0].strip()[:64]
        return (self.client_address[0] if self.client_address else "0.0.0.0")[:64]

    def _country(self) -> str:
        c = (self.headers.get("CF-IPCountry") or "").strip().upper()
        return c if c and c != "XX" else "ID/Direct"

    def _is_authed(self) -> bool:
        raw_cookie = self.headers.get("Cookie", "")
        if not raw_cookie:
            return False
        cookie = SimpleCookie()
        try:
            cookie.load(raw_cookie)
        except Exception:
            return False
        morsel = cookie.get("zan_admin")
        if not morsel:
            return False
        tok = morsel.value
        now = time.time()
        exp = _sessions.get(tok)
        if not exp or exp < now:
            _sessions.pop(tok, None)
            return False
        return True

    def _send_json(self, code: int, obj: dict, extra_headers=None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate")
        if extra_headers:
            for k, v in extra_headers:
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self, max_bytes: int = 98304):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return None
        if length <= 0 or length > max_bytes:
            return None
        raw = self.rfile.read(length)
        try:
            data = json.loads(raw.decode("utf-8-sig"))
            return data if isinstance(data, dict) else None
        except Exception:
            return None

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/")
        qs = parse_qs(parsed.query)

        if path == "/api/admin/me":
            self._send_json(200, {"authenticated": self._is_authed(), "user": ADMIN_USER if self._is_authed() else None})
            return

        if path == "/api/admin/overview":
            if not self._is_authed():
                self._send_json(401, {"error": "unauthorized"})
                return
            flt = (qs.get("filter", ["all"])[0] or "all").lower()
            today_pfx = today_wib_prefix()

            with _db_lock, sqlite3.connect(DB_PATH) as conn:
                conn.row_factory = sqlite3.Row
                total_visitors = conn.execute("SELECT COUNT(DISTINCT COALESCE(NULLIF(visitor_id,''), ip)) FROM visits").fetchone()[0]
                today_visits = conn.execute("SELECT COUNT(*) FROM visits WHERE updated_at LIKE ?", (f"{today_pfx}%",)).fetchone()[0]
                real_scans = conn.execute("SELECT COUNT(*) FROM inspections WHERE is_preset = 0").fetchone()[0]
                preset_scans = conn.execute("SELECT COUNT(*) FROM inspections WHERE is_preset = 1").fetchone()[0]
                avg_row = conn.execute(
                    "SELECT AVG(score) AS avg_score, AVG(battery_health) AS avg_bat, AVG(ai_score) AS avg_ai FROM inspections WHERE is_preset = 0"
                ).fetchone()

                insp_where = ""
                insp_params = ()
                if flt == "real":
                    insp_where = "WHERE is_preset = 0"
                elif flt == "today":
                    insp_where = "WHERE created_at LIKE ?"
                    insp_params = (f"{today_pfx}%",)

                insp_rows = conn.execute(
                    f"""
                    SELECT id, created_at, visitor_id, ip, country, source, is_preset,
                           model, manufacturer, cpu, gpu, ram_str, storage_str,
                           battery_health, battery_cycles, score, verdict, ai_score, ai_label
                    FROM inspections {insp_where}
                    ORDER BY id DESC LIMIT 200
                    """,
                    insp_params,
                ).fetchall()

                visit_where = "WHERE updated_at LIKE ?" if flt == "today" else ""
                visit_params = (f"{today_pfx}%",) if flt == "today" else ()
                visit_rows = conn.execute(
                    f"""
                    SELECT id, created_at, updated_at, visitor_id, ip, country,
                           os_browser, user_agent, screen, web_gpu, tz_lang, referrer, last_action, hit_count
                    FROM visits {visit_where}
                    ORDER BY updated_at DESC LIMIT 200
                    """,
                    visit_params,
                ).fetchall()

            self._send_json(
                200,
                {
                    "stats": {
                        "unique_visitors": total_visitors,
                        "today_sessions": today_visits,
                        "real_inspections": real_scans,
                        "preset_inspections": preset_scans,
                        "avg_score": round(avg_row["avg_score"], 1) if avg_row["avg_score"] is not None else None,
                        "avg_battery": round(avg_row["avg_bat"], 1) if avg_row["avg_bat"] is not None else None,
                        "avg_ai": round(avg_row["avg_ai"], 1) if avg_row["avg_ai"] is not None else None,
                    },
                    "inspections": [dict(r) for r in insp_rows],
                    "visits": [dict(r) for r in visit_rows],
                    "server_time": now_wib_str(),
                },
            )
            return

        if path.startswith("/api/admin/inspection/"):
            if not self._is_authed():
                self._send_json(401, {"error": "unauthorized"})
                return
            try:
                iid = int(path.split("/")[-1])
            except ValueError:
                self._send_json(400, {"error": "bad_id"})
                return
            with _db_lock, sqlite3.connect(DB_PATH) as conn:
                conn.row_factory = sqlite3.Row
                row = conn.execute("SELECT * FROM inspections WHERE id = ?", (iid,)).fetchone()
            if not row:
                self._send_json(404, {"error": "not_found"})
                return
            d = dict(row)
            try:
                d["parsed_json"] = json.loads(d.pop("full_json") or "{}")
            except Exception:
                d["parsed_json"] = {}
            self._send_json(200, d)
            return

        self._send_json(404, {"error": "not_found"})

    def do_POST(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        ip = self._client_ip()
        country = self._country()
        ua = (self.headers.get("User-Agent") or "")[:300]

        # 1. Public Visitor / Action Tracking
        if path == "/api/track/visit":
            payload = self._read_json(12288)
            if not payload:
                self._send_json(400, {"error": "bad_payload"})
                return
            vid = str(payload.get("visitor_id") or "")[:40]
            screen = str(payload.get("screen") or "")[:64]
            web_gpu = str(payload.get("web_gpu") or "")[:120]
            tz_lang = str(payload.get("tz_lang") or "")[:64]
            referrer = str(payload.get("referrer") or "")[:160]
            action = str(payload.get("action") or "Buka Web")[:80]
            os_br = str(payload.get("os_browser") or parse_ua_short(ua))[:80]
            ts = now_wib_str()

            # Group activity within 20 minutes for the same visitor_id + ip
            cutoff_dt = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=7))) - datetime.timedelta(minutes=20)
            cutoff_str = cutoff_dt.strftime("%Y-%m-%d %H:%M:%S")

            with _db_lock, sqlite3.connect(DB_PATH) as conn:
                existing = conn.execute(
                    "SELECT id, hit_count FROM visits WHERE visitor_id = ? AND ip = ? AND updated_at >= ? ORDER BY id DESC LIMIT 1",
                    (vid, ip, cutoff_str),
                ).fetchone()
                if existing:
                    conn.execute(
                        "UPDATE visits SET updated_at = ?, last_action = ?, hit_count = ?, screen = COALESCE(NULLIF(?,''), screen), web_gpu = COALESCE(NULLIF(?,''), web_gpu) WHERE id = ?",
                        (ts, action, (existing[1] or 1) + 1, screen, web_gpu, existing[0]),
                    )
                else:
                    conn.execute(
                        """
                        INSERT INTO visits (created_at, updated_at, visitor_id, ip, country, os_browser, user_agent, screen, web_gpu, tz_lang, referrer, last_action, hit_count)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
                        """,
                        (ts, ts, vid, ip, country, os_br, ua, screen, web_gpu, tz_lang, referrer, action),
                    )
                conn.commit()
            self._send_json(200, {"ok": True})
            return

        # 2. Public Laptop Inspection Logging
        if path == "/api/track/inspection":
            payload = self._read_json(98304)
            if not payload:
                self._send_json(400, {"error": "bad_payload"})
                return
            vid = str(payload.get("visitor_id") or "")[:40]
            source = str(payload.get("source") or "Manual")[:40]
            is_preset = 1 if payload.get("is_preset") else 0
            rep = payload.get("report") if isinstance(payload.get("report"), dict) else {}
            score = int(payload.get("score") or 0)
            verdict = str(payload.get("verdict") or "-")[:40]
            ai_score = payload.get("ai_score")
            ai_score = int(ai_score) if isinstance(ai_score, (int, float)) else None
            ai_label = str(payload.get("ai_label") or "")[:40]

            model = str(rep.get("model") or "Unknown Laptop")[:120]
            mfg = str(rep.get("manufacturer") or "-")[:80]
            cpu = str(rep.get("cpu") or "-")[:120]
            gpu = str(rep.get("gpu") or "-")[:160]
            ram_str = f"{rep.get('ram_gb') or '?'} GB {rep.get('ram_type') or ''}".strip()[:60]

            disks = rep.get("disks") if isinstance(rep.get("disks"), list) else []
            if disks:
                storage_str = " + ".join(
                    f"{dk.get('type','SSD')} {dk.get('size_gb') or dk.get('size_gib') or ''}GB" for dk in disks[:3] if isinstance(dk, dict)
                )[:100]
            else:
                storage_str = str(rep.get("storage_type") or "-")[:60]

            bh = rep.get("battery_health")
            bh = float(bh) if isinstance(bh, (int, float)) else None
            bcyc = rep.get("battery_cycles")
            bcyc = int(bcyc) if isinstance(bcyc, (int, float)) else None
            ts = now_wib_str()

            with _db_lock, sqlite3.connect(DB_PATH) as conn:
                conn.execute(
                    """
                    INSERT INTO inspections (
                        created_at, visitor_id, ip, country, source, is_preset,
                        model, manufacturer, cpu, gpu, ram_str, storage_str,
                        battery_health, battery_cycles, score, verdict, ai_score, ai_label, full_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        ts, vid, ip, country, source, is_preset,
                        model, mfg, cpu, gpu, ram_str, storage_str,
                        bh, bcyc, score, verdict, ai_score, ai_label,
                        json.dumps(rep, ensure_ascii=False),
                    ),
                )
                # Also update latest visit's last_action
                conn.execute(
                    "UPDATE visits SET updated_at = ?, last_action = ? WHERE id = (SELECT id FROM visits WHERE visitor_id = ? ORDER BY id DESC LIMIT 1)",
                    (ts, f"Cek Laptop: {model[:36]} ({score}%)", vid),
                )
                conn.commit()
            self._send_json(200, {"ok": True})
            return

        # 3. Admin Login
        if path == "/api/admin/login":
            now = time.time()
            attempts = [t for t in _login_attempts.get(ip, []) if now - t < 300]
            if len(attempts) >= 10:
                self._send_json(429, {"error": "Terlalu banyak percobaan login. Tunggu 5 menit."})
                return

            payload = self._read_json(4096) or {}
            user = str(payload.get("username") or "").strip()
            pw = str(payload.get("password") or "")
            if verify_password(user, pw):
                _login_attempts.pop(ip, None)
                token = secrets.token_urlsafe(32)
                _sessions[token] = now + 7 * 86400
                cookie_hdr = f"zan_admin={token}; Path=/; HttpOnly; SameSite=Strict; Max-Age=604800; Secure"
                self._send_json(200, {"ok": True, "user": ADMIN_USER}, [("Set-Cookie", cookie_hdr)])
            else:
                attempts.append(now)
                _login_attempts[ip] = attempts
                self._send_json(401, {"error": "Username atau password salah bro!"})
            return

        # 4. Admin Logout
        if path == "/api/admin/logout":
            raw_cookie = self.headers.get("Cookie", "")
            cookie = SimpleCookie()
            try:
                cookie.load(raw_cookie)
                if "zan_admin" in cookie:
                    _sessions.pop(cookie["zan_admin"].value, None)
            except Exception:
                pass
            clear_hdr = "zan_admin=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0; Secure"
            self._send_json(200, {"ok": True}, [("Set-Cookie", clear_hdr)])
            return

        # 5. Admin Delete / Maintenance
        if path == "/api/admin/delete":
            if not self._is_authed():
                self._send_json(401, {"error": "unauthorized"})
                return
            payload = self._read_json(4096) or {}
            action = payload.get("action")
            with _db_lock, sqlite3.connect(DB_PATH) as conn:
                if action == "clear_presets":
                    conn.execute("DELETE FROM inspections WHERE is_preset = 1")
                elif payload.get("type") == "inspection" and payload.get("id"):
                    conn.execute("DELETE FROM inspections WHERE id = ?", (int(payload["id"]),))
                elif payload.get("type") == "visit" and payload.get("id"):
                    conn.execute("DELETE FROM visits WHERE id = ?", (int(payload["id"]),))
                conn.commit()
            self._send_json(200, {"ok": True})
            return

        self._send_json(404, {"error": "not_found"})


if __name__ == "__main__":
    init_db()
    server = ThreadingHTTPServer((HOST, PORT), TelemetryHandler)
    print(f"ZanCheck Telemetry & Admin API listening on http://{HOST}:{PORT}")
    server.serve_forever()
