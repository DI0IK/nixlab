#!/usr/bin/env python3
"""Lightweight mc-router inspector and honeypot telemetry exporter.

Tails docker-mc-router.service logs from systemd-journal, tracks active player
sessions and mc-router routes, enriches client IPs via cached ip-api.com batch
lookups, emits structured JSON events to stdout (for Alloy/Loki), and serves:
  - GET /metrics  (Prometheus exposition format)
  - GET /status   (JSON snapshot of active players, routes, recent scanners)
"""

from collections import Counter, deque
import http.server
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

LISTEN_ADDR = os.environ.get("INSPECTOR_LISTEN_ADDR", "10.100.0.2")
LISTEN_PORT = int(os.environ.get("INSPECTOR_LISTEN_PORT", "9105"))
ROUTER_API = os.environ.get("MC_ROUTER_API", "http://127.0.0.1:8081")
FALLBACK_BACKEND = os.environ.get("FALLBACK_BACKEND", "127.0.0.1:25564")
CACHE_PATH = os.environ.get("IP_CACHE_PATH", "/var/lib/mc-router-inspector/ip_cache.json")
JOURNAL_UNIT = os.environ.get("MC_ROUTER_UNIT", "docker-mc-router.service")
CACHE_TTL_SECONDS = 7 * 24 * 3600
ENRICH_INTERVAL_SECONDS = 5.0
ROUTE_POLL_INTERVAL_SECONDS = 30.0
MAX_RECENT_EVENTS = 100
BACKFILL_LINES = int(os.environ.get("BACKFILL_LINES", "500"))

KV_RE = re.compile(r'(\w+)=("([^"]*)"|[^\s]*)')


def parse_logfmt(line):
    kv = {}
    for m in KV_RE.finditer(line):
        kv[m.group(1)] = m.group(3) if m.group(3) is not None else m.group(2)
    return kv


def split_host_port(addr):
    if not addr:
        return "", ""
    if addr.startswith("[") and "]:" in addr:
        host, port = addr[1:].rsplit("]:", 1)
        return host, port
    if ":" in addr:
        return addr.rsplit(":", 1)
    return addr, ""


def prom_escape(val):
    return str(val).replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def format_labels(labels):
    if not labels:
        return ""
    parts = [f'{k}="{prom_escape(v)}"' for k, v in labels.items()]
    return "{" + ",".join(parts) + "}"


def classify_error(msg, err_text):
    combined = f"{msg} {err_text}".lower()
    if "i/o timeout" in combined or "timeout" in combined:
        return "timeout"
    if "unexpected packetid" in combined:
        return "unexpected_packet_id"
    if "connection reset by peer" in combined:
        return "relay_reset"
    if "eof" in combined:
        return "eof"
    return "other"


class IPCache:
    def __init__(self, path, ttl=CACHE_TTL_SECONDS):
        self.path = path
        self.ttl = ttl
        self.lock = threading.Lock()
        self.data = {}
        self.pending = set()
        self._load()

    def _load(self):
        try:
            with open(self.path, "r", encoding="utf-8") as f:
                raw = json.load(f)
            if isinstance(raw, dict):
                self.data = raw
        except FileNotFoundError:
            pass
        except Exception as e:
            print(f"[WARN] Failed loading IP cache {self.path}: {e}", file=sys.stderr, flush=True)

    def _save(self):
        try:
            parent = os.path.dirname(self.path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            tmp = f"{self.path}.tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.data, f)
            os.replace(tmp, self.path)
        except Exception as e:
            print(f"[WARN] Failed saving IP cache {self.path}: {e}", file=sys.stderr, flush=True)

    def get(self, ip):
        now = time.time()
        with self.lock:
            entry = self.data.get(ip)
            if entry and (now - entry.get("fetched_at", 0)) < self.ttl:
                return entry
            if ip and not ip.startswith(("127.", "10.", "192.168.", "172.30.", "::1")):
                self.pending.add(ip)
            return entry

    def pop_batch(self, max_size=100):
        with self.lock:
            batch = list(self.pending)[:max_size]
            for ip in batch:
                self.pending.discard(ip)
            return batch

    def put_many(self, results):
        now = time.time()
        with self.lock:
            for r in results:
                ip = r.get("query")
                if not ip:
                    continue
                as_field = r.get("as", "") or ""
                asn = as_field.split(" ", 1)[0] if as_field else "unknown"
                org = r.get("org") or r.get("isp") or r.get("asname") or "unknown"
                self.data[ip] = {
                    "country": r.get("countryCode") or "ZZ",
                    "city": r.get("city") or "",
                    "asn": asn,
                    "org": org,
                    "isp": r.get("isp") or "",
                    "is_hosting": bool(r.get("hosting", False)),
                    "is_proxy": bool(r.get("proxy", False)),
                    "fetched_at": now,
                }
            self._save()

    def size(self):
        with self.lock:
            return len(self.data)


class InspectorState:
    def __init__(self, ip_cache):
        self.ip_cache = ip_cache
        self.lock = threading.Lock()
        self.active_conns = {}  # client_addr -> {ip, player, server, backend, category, start_ts}
        self.routes = {}  # server -> backend
        self.connections_total = Counter()  # (server, backend, category) -> count
        self.honeypot_hits_total = Counter()  # (country, asn, org, is_proxy, is_hosting) -> count
        self.bytes_total = Counter()  # (player, server, direction) -> bytes
        self.errors_total = Counter()  # error_type -> count
        self.enrichment_errors_total = 0
        self.pending_honeypot_events = deque()  # events waiting for IP lookup
        self.recent_events = deque(maxlen=MAX_RECENT_EVENTS)
        self.last_player_by_client = {}  # client_addr -> (player, server) for relay byte attribution

    def _emit_json(self, event, record_recent=True):
        if record_recent:
            self.recent_events.appendleft(event)
        print(json.dumps(event, separators=(",", ":")), flush=True)

    def _enrich_or_queue(self, event, emit=True):
        ip = event.get("ip", "")
        meta = self.ip_cache.get(ip)
        if meta:
            event["country"] = meta.get("country", "ZZ")
            event["asn"] = meta.get("asn", "unknown")
            event["org"] = meta.get("org", "unknown")
            event["is_hosting"] = bool(meta.get("is_hosting", False))
            event["is_proxy"] = bool(meta.get("is_proxy", False))
            if event.get("event") in ("honeypot_hit", "error"):
                key = (
                    event["country"],
                    event["asn"],
                    event["org"],
                    str(event["is_proxy"]).lower(),
                    str(event["is_hosting"]).lower(),
                )
                self.honeypot_hits_total[key] += 1
            if emit:
                self._emit_json(event)
        else:
            if emit:
                self.pending_honeypot_events.append(event)

    def flush_pending_events(self):
        with self.lock:
            remaining = deque()
            while self.pending_honeypot_events:
                ev = self.pending_honeypot_events.popleft()
                ip = ev.get("ip", "")
                meta = self.ip_cache.get(ip)
                if meta:
                    ev["country"] = meta.get("country", "ZZ")
                    ev["asn"] = meta.get("asn", "unknown")
                    ev["org"] = meta.get("org", "unknown")
                    ev["is_hosting"] = bool(meta.get("is_hosting", False))
                    ev["is_proxy"] = bool(meta.get("is_proxy", False))
                    if ev.get("event") in ("honeypot_hit", "error"):
                        key = (
                            ev["country"],
                            ev["asn"],
                            ev["org"],
                            str(ev["is_proxy"]).lower(),
                            str(ev["is_hosting"]).lower(),
                        )
                        self.honeypot_hits_total[key] += 1
                    self._emit_json(ev)
                else:
                    # Wait briefly for lookup before emitting as unknown
                    ev["_retries"] = ev.get("_retries", 0) + 1
                    if ev["_retries"] >= 3:
                        ev.pop("_retries", None)
                        ev.setdefault("country", "ZZ")
                        ev.setdefault("asn", "unknown")
                        ev.setdefault("org", "unknown")
                        ev.setdefault("is_hosting", False)
                        ev.setdefault("is_proxy", False)
                        if ev.get("event") in ("honeypot_hit", "error"):
                            key = ("ZZ", "unknown", "unknown", "false", "false")
                            self.honeypot_hits_total[key] += 1
                        self._emit_json(ev)
                    else:
                        remaining.append(ev)
            self.pending_honeypot_events = remaining

    def handle_line(self, line, is_backfill=False):
        line = line.strip()
        if not line:
            return
        kv = parse_logfmt(line)
        msg = kv.get("msg", "")
        level = kv.get("level", "")
        ts = time.time()

        with self.lock:
            if msg == "Connecting to backend":
                client = kv.get("client", "")
                ip, _ = split_host_port(client)
                backend = kv.get("backendHostPort", "")
                server = kv.get("server", "") or "unknown"
                raw_player = kv.get("player", "")
                player = raw_player.split("/", 1)[0] if raw_player else ""
                is_honeypot = backend == FALLBACK_BACKEND
                category = "honeypot" if is_honeypot else "player"

                self.active_conns[client] = {
                    "client": client,
                    "ip": ip,
                    "player": player,
                    "server": server,
                    "backend": backend,
                    "category": category,
                    "start_ts": ts,
                }
                self.last_player_by_client[client] = (player, server)

                if not is_backfill:
                    self.connections_total[(server, backend, category)] += 1
                    if is_honeypot:
                        self._enrich_or_queue({
                            "event": "honeypot_hit",
                            "ts": int(ts),
                            "ip": ip,
                            "server": server,
                            "backend": backend,
                            "player": player,
                        })
                    elif player:
                        self._enrich_or_queue({
                            "event": "player_connect",
                            "ts": int(ts),
                            "ip": ip,
                            "server": server,
                            "backend": backend,
                            "player": player,
                        })

            elif msg in ("Finished relay frontend->backend", "Finished relay backend->frontend"):
                if is_backfill:
                    return
                client = kv.get("client", "")
                try:
                    amount = int(kv.get("amount", "0"))
                except ValueError:
                    amount = 0
                raw_player = kv.get("player", "")
                player = raw_player.split("/", 1)[0] if raw_player else ""
                conn = self.active_conns.get(client)
                server = conn["server"] if conn else self.last_player_by_client.get(client, ("", "unknown"))[1]
                if not player and conn:
                    player = conn["player"]
                if player and amount > 0:
                    direction = "up" if "frontend->backend" in msg else "down"
                    self.bytes_total[(player, server, direction)] += amount

            elif msg == "Closed connection to backend":
                client = kv.get("client", "")
                conn = self.active_conns.pop(client, None)
                if not is_backfill and conn and conn.get("category") == "player" and conn.get("player"):
                    self._emit_json({
                        "event": "player_disconnect",
                        "ts": int(ts),
                        "ip": conn["ip"],
                        "server": conn["server"],
                        "backend": conn["backend"],
                        "player": conn["player"],
                        "duration_s": int(max(0, ts - conn["start_ts"])),
                    })
                if len(self.last_player_by_client) > 2000:
                    self.last_player_by_client.clear()

            elif level == "error":
                if is_backfill:
                    return
                err_text = kv.get("error", "")
                err_type = classify_error(msg, err_text)
                self.errors_total[err_type] += 1
                client = kv.get("client") or kv.get("clientAddr") or ""
                ip, _ = split_host_port(client)
                self._enrich_or_queue({
                    "event": "error",
                    "ts": int(ts),
                    "ip": ip,
                    "error_type": err_type,
                    "msg": msg,
                    "detail": err_text,
                })

            elif msg == "Created route mapping":
                server = kv.get("serverAddress")
                backend = kv.get("backend")
                if server and backend:
                    self.routes[server] = backend

    def set_routes(self, routes):
        with self.lock:
            self.routes = dict(routes)

    def inc_enrichment_error(self):
        with self.lock:
            self.enrichment_errors_total += 1

    def render_metrics(self):
        lines = []
        with self.lock:
            lines.append("# HELP mc_active_connections Currently active connections through mc-router.")
            lines.append("# TYPE mc_active_connections gauge")
            active_counts = Counter()
            for c in self.active_conns.values():
                active_counts[(c["player"], c["server"], c["backend"], c["category"])] += 1
            for (player, server, backend, category), cnt in sorted(active_counts.items()):
                lines.append(
                    f'mc_active_connections{format_labels({"player": player, "server": server, "backend": backend, "category": category})} {cnt}'
                )

            lines.append("# HELP mc_active_connection_start_timestamp_seconds Unix start timestamp for active player sessions.")
            lines.append("# TYPE mc_active_connection_start_timestamp_seconds gauge")
            for c in self.active_conns.values():
                if c["category"] == "player" and c["player"]:
                    lines.append(
                        f'mc_active_connection_start_timestamp_seconds{format_labels({"player": c["player"], "server": c["server"], "client_ip": c["ip"]})} {int(c["start_ts"])}'
                    )

            lines.append("# HELP mc_connections_total Total connections routed by mc-router.")
            lines.append("# TYPE mc_connections_total counter")
            for (server, backend, category), cnt in sorted(self.connections_total.items()):
                lines.append(
                    f'mc_connections_total{format_labels({"server": server, "backend": backend, "category": category})} {cnt}'
                )

            lines.append("# HELP mc_honeypot_hits_total Total honeypot/scanner hits enriched with ASN/country.")
            lines.append("# TYPE mc_honeypot_hits_total counter")
            for (country, asn, org, is_proxy, is_hosting), cnt in sorted(self.honeypot_hits_total.items()):
                lines.append(
                    f'mc_honeypot_hits_total{format_labels({"country": country, "asn": asn, "org": org, "is_proxy": is_proxy, "is_hosting": is_hosting})} {cnt}'
                )

            lines.append("# HELP mc_bytes_transferred_total Bytes relayed for named player sessions.")
            lines.append("# TYPE mc_bytes_transferred_total counter")
            for (player, server, direction), cnt in sorted(self.bytes_total.items()):
                lines.append(
                    f'mc_bytes_transferred_total{format_labels({"player": player, "server": server, "direction": direction})} {cnt}'
                )

            lines.append("# HELP mc_errors_total Error events observed in mc-router logs.")
            lines.append("# TYPE mc_errors_total counter")
            for err_type, cnt in sorted(self.errors_total.items()):
                lines.append(f'mc_errors_total{format_labels({"type": err_type})} {cnt}')

            lines.append("# HELP mc_routes_active Active serverAddress->backend mappings in mc-router.")
            lines.append("# TYPE mc_routes_active gauge")
            for server, backend in sorted(self.routes.items()):
                lines.append(f'mc_routes_active{format_labels({"server": server, "backend": backend})} 1')

            lines.append("# HELP mc_enrichment_cache_size Number of IPs cached in IP enrichment cache.")
            lines.append("# TYPE mc_enrichment_cache_size gauge")
            lines.append(f"mc_enrichment_cache_size {self.ip_cache.size()}")

            lines.append("# HELP mc_enrichment_errors_total Failed IP enrichment batch lookups.")
            lines.append("# TYPE mc_enrichment_errors_total counter")
            lines.append(f"mc_enrichment_errors_total {self.enrichment_errors_total}")

        return "\n".join(lines) + "\n"

    def render_status(self):
        now = time.time()
        with self.lock:
            players = [
                {
                    "player": c["player"],
                    "ip": c["ip"],
                    "server": c["server"],
                    "backend": c["backend"],
                    "duration_s": int(max(0, now - c["start_ts"])),
                }
                for c in self.active_conns.values()
                if c["category"] == "player"
            ]
            return {
                "active_players": players,
                "active_connection_count": len(self.active_conns),
                "routes": dict(self.routes),
                "recent_events": list(self.recent_events)[:50],
            }


def enrichment_loop(state, ip_cache):
    while True:
        time.sleep(ENRICH_INTERVAL_SECONDS)
        batch = ip_cache.pop_batch(100)
        if batch:
            try:
                req = urllib.request.Request(
                    "http://ip-api.com/batch?fields=query,countryCode,city,isp,org,as,asname,hosting,proxy",
                    data=json.dumps(batch).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=10) as resp:
                    results = json.loads(resp.read().decode("utf-8"))
                if isinstance(results, list):
                    ip_cache.put_many(results)
            except Exception as e:
                state.inc_enrichment_error()
                print(f"[WARN] IP enrichment batch failed: {e}", file=sys.stderr, flush=True)
        state.flush_pending_events()


def route_poll_loop(state):
    while True:
        try:
            with urllib.request.urlopen(f"{ROUTER_API}/routes", timeout=5) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            if isinstance(data, dict):
                state.set_routes(data)
        except Exception as e:
            print(f"[WARN] Route poll failed: {e}", file=sys.stderr, flush=True)
        time.sleep(ROUTE_POLL_INTERVAL_SECONDS)


def journal_loop(state):
    # Best-effort backfill of currently open sessions
    if BACKFILL_LINES > 0:
        try:
            out = subprocess.check_output(
                ["journalctl", "-u", JOURNAL_UNIT, "-n", str(BACKFILL_LINES), "-o", "cat", "--no-pager"],
                text=True,
                stderr=subprocess.DEVNULL,
            )
            for line in out.splitlines():
                state.handle_line(line, is_backfill=True)
        except Exception as e:
            print(f"[WARN] Journal backfill failed: {e}", file=sys.stderr, flush=True)

    while True:
        proc = subprocess.Popen(
            ["journalctl", "-u", JOURNAL_UNIT, "-f", "-n", "0", "-o", "cat", "--no-pager"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        try:
            assert proc.stdout is not None
            for line in proc.stdout:
                state.handle_line(line, is_backfill=False)
        finally:
            proc.terminate()
            proc.wait(timeout=5)
        time.sleep(2)


def make_handler(state):
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/metrics":
                body = state.render_metrics().encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif self.path == "/status":
                body = json.dumps(state.render_status(), indent=2).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_response(404)
                self.end_headers()

        def log_message(self, format, *args):
            return  # Keep stdout clean for structured JSON events

    return Handler


def main():
    ip_cache = IPCache(CACHE_PATH)
    state = InspectorState(ip_cache)

    threading.Thread(target=enrichment_loop, args=(state, ip_cache), daemon=True).start()
    threading.Thread(target=route_poll_loop, args=(state,), daemon=True).start()
    threading.Thread(target=journal_loop, args=(state,), daemon=True).start()

    server = http.server.ThreadingHTTPServer((LISTEN_ADDR, LISTEN_PORT), make_handler(state))
    print(json.dumps({"event": "inspector_started", "listen": f"{LISTEN_ADDR}:{LISTEN_PORT}"}), flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
