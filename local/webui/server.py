#!/usr/bin/env python3
"""Qwen4 Console - local dashboard backend for llama.cpp on the RTX 3090.

Stdlib only. Serves the static UI and proxies three things:
  GET  /api/state    llama.cpp /props + /metrics + /slots, plus nvidia-smi, in one payload
  GET  /api/history  completed requests, derived from engine counter deltas
  POST /api/probe    streaming passthrough to /v1/chat/completions (avoids browser CORS)

The engine has no per-request log, so history rows are reconstructed from the
Prometheus counters: a row closes when the counters stop moving for two polls.
Usage: python server.py [port] [llama_port]
"""
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8098
LLAMA = "http://127.0.0.1:%s" % (sys.argv[2] if len(sys.argv) > 2 else "8099")

GPU_FIELDS = ("memory.used,memory.total,temperature.gpu,power.draw,"
              "utilization.gpu,clocks.sm,clocks.mem,name")
GPU_CMD = ["nvidia-smi", "--query-gpu=" + GPU_FIELDS, "--format=csv,noheader,nounits"]

STARTED = time.time()
_lock = threading.Lock()
_gpu_cache = {"at": 0.0, "data": None}
_prev = {}          # previous counter snapshot
_current = None     # request row being accumulated
_history = []       # newest first
_met = {}           # latest metrics snapshot, refreshed by the background poller
HISTORY_MAX = 40
_RATIO = [1.9]      # EMA of generated tokens per decode step, used for the live speed estimate

MIME = {".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8",
        ".js": "application/javascript; charset=utf-8", ".svg": "image/svg+xml",
        ".woff2": "font/woff2", ".png": "image/png", ".ico": "image/x-icon",
        ".txt": "text/plain; charset=utf-8", ".json": "application/json"}


def llama_get(path, timeout=3.0):
    try:
        with urllib.request.urlopen(LLAMA + path, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return None


def llama_text(path, timeout=3.0):
    try:
        with urllib.request.urlopen(LLAMA + path, timeout=timeout) as r:
            return r.read().decode("utf-8", "replace")
    except Exception:
        return None


def parse_metrics(text):
    """Prometheus text -> {name: float}, 'llamacpp:' prefix stripped."""
    out = {}
    if not text:
        return out
    for line in text.splitlines():
        if not line or line[0] == "#":
            continue
        m = re.match(r"^([A-Za-z_:][\w:]*)(?:\{[^}]*\})?\s+([-\d.eE+]+)$", line.strip())
        if not m:
            continue
        name = m.group(1).split(":")[-1]
        try:
            out[name] = float(m.group(2))
        except ValueError:
            pass
    return out


def gpu():
    now = time.time()
    if _gpu_cache["data"] is not None and now - _gpu_cache["at"] < 1.0:
        return _gpu_cache["data"]
    data = None
    try:
        raw = subprocess.run(GPU_CMD, capture_output=True, text=True, timeout=4,
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        first = (raw.stdout or "").strip().splitlines()[0]
        p = [x.strip() for x in first.split(",")]
        data = {
            "vram_used": float(p[0]), "vram_total": float(p[1]),
            "temp": float(p[2]), "power": float(p[3]), "util": float(p[4]),
            "clock_sm": float(p[5]), "clock_mem": float(p[6]), "name": p[7],
        }
    except Exception:
        data = None
    _gpu_cache.update(at=now, data=data)
    return data


FIELDS = {"prompt_tokens_total": "prompt_tokens",
          "tokens_predicted_total": "gen_tokens",
          "prompt_seconds_total": "prompt_s",
          "tokens_predicted_seconds_total": "gen_s",
          "spec_decode_num_draft_tokens_total": "draft",
          "spec_decode_num_accepted_tokens_total": "accepted"}


def close_row():
    """Push the row being accumulated into the history. Caller holds the lock."""
    global _current
    if not _current:
        _current = None
        return
    row = dict(_current)
    row.pop("idle", None)
    row["ended"] = time.time()
    row["decode_tps"] = round(row["gen_tokens"] / row["gen_s"], 1) if row["gen_s"] > 0 else None
    row["prefill_tps"] = round(row["prompt_tokens"] / row["prompt_s"], 1) if row["prompt_s"] > 0 else None
    row["accept"] = round(100.0 * row["accepted"] / row["draft"], 1) if row["draft"] > 0 else None
    steps = row.pop("steps", 0.0)
    row["prompt_tokens"] = int(row["prompt_tokens"])
    row["gen_tokens"] = int(row["gen_tokens"])
    if steps > 0 and row["gen_tokens"] > 0:
        row["tokens_per_step"] = round(row["gen_tokens"] / steps, 2)
        _RATIO[0] = 0.7 * _RATIO[0] + 0.3 * row["tokens_per_step"]
    if row["gen_tokens"] or row["prompt_tokens"]:
        _history.insert(0, row)
        del _history[HISTORY_MAX:]
    _current = None


def track(met, slot=None):
    """Build request rows from counter deltas. Caller holds the lock.

    The counters are global, so the row boundary comes from the slot's id_task: a new
    id means a new request. requests_processing cannot be used to close a row - it only
    counts prompt processing and drops to 0 while the model is decoding.
    """
    global _prev, _current
    keys = tuple(FIELDS)
    prev, now = _prev, {k: met.get(k, 0.0) for k in keys}
    steps_now = met.get("n_decode_total", 0.0)
    steps_prev = prev.get("n_decode_total", steps_now)
    proc = bool((slot or {}).get("is_processing"))
    d = {k: now[k] - prev.get(k, now[k]) for k in keys}
    if any(v < 0 for v in d.values()) or steps_now < steps_prev:   # engine restarted
        d = {k: 0.0 for k in keys}
        _current = None
        steps_prev = steps_now
    moved = d["tokens_predicted_total"] > 0 or d["prompt_tokens_total"] > 0

    # id_task is per *task*, not per request, and the token counters are only published when
    # a request finishes (n_decode_total is the only live counter). So a row closes when the
    # slot stops processing, and a new prompt arriving after generated tokens means a new
    # request began. Anything based on "quiet polls" alone splits a long generation.
    if _current is not None and d["prompt_tokens_total"] > 0 and _current["gen_tokens"] > 0:
        close_row()
    if moved:
        if _current is None:
            _current = {"at": time.time(), "prompt_tokens": 0.0, "gen_tokens": 0.0,
                        "prompt_s": 0.0, "gen_s": 0.0, "draft": 0.0, "accepted": 0.0,
                        "steps": 0.0, "idle": 0}
        for k, dk in FIELDS.items():
            _current[dk] += d[k]
    if _current is not None:
        _current["steps"] += max(0.0, steps_now - steps_prev)
        if moved:
            _current["idle"] = 0
        else:
            _current["idle"] += 1
            if not proc and _current["idle"] >= 2:
                close_row()
    prev.clear()
    prev.update(now)
    prev["n_decode_total"] = steps_now
    _prev = prev


def model_name(props):
    """Friendly model name from the shard path: …-UD-IQ4_XS-00001-of-00002.gguf -> Qwen4-35B-A3B-UD-IQ4_XS."""
    p = (props or {}).get("model_path") or (props or {}).get("model_alias") or ""
    if not p:
        return None
    base = os.path.basename(p.replace("\\", "/"))
    base = re.sub(r"-\d{5}-of-\d{5}\.gguf$", "", base)
    return re.sub(r"\.gguf$", "", base)


def poller():
    """Poll the engine counters on our own clock.

    History must be captured even when no browser is open, so this runs in the
    dashboard process rather than being driven by /api/state.
    """
    while True:
        met = parse_metrics(llama_text("/metrics", timeout=2.5))
        if met:
            slots = llama_get("/slots", timeout=2.5)
            slot = slots[0] if isinstance(slots, list) and slots else None
            with _lock:
                _met.clear()
                _met.update(met)
                track(met, slot)
        time.sleep(1.0)


def slot_detail(slots):
    """The engine exposes the last request per slot: prompt length, cache hit, sampling."""
    if not isinstance(slots, list) or not slots:
        return None
    s = slots[0] or {}
    params = s.get("params") or {}
    nt = (s.get("next_token") or [{}])[0] or {}
    return {
        "prompt_tokens": s.get("n_prompt_tokens"),
        "cache_tokens": s.get("n_prompt_tokens_cache"),
        "processed": s.get("n_prompt_tokens_processed"),
        "max_tokens": params.get("max_tokens") or params.get("n_predict"),
        "temperature": params.get("temperature"),
        "top_p": params.get("top_p"),
        "top_k": params.get("top_k"),
        "is_processing": s.get("is_processing"),
        "n_decoded": nt.get("n_decoded"),
    }


def state():
    props = llama_get("/props")
    slots = llama_get("/slots")
    with _lock:
        met = dict(_met)
        hist = list(_history)[:12]
        cur = dict(_current) if _current else None
    gen = props.get("default_generation_settings", {}) if props else {}
    slot = slot_detail(slots)
    live = {"steps_per_s": 0.0, "decode_est": 0.0, "tokens_per_step": round(_RATIO[0], 2)}
    if cur and cur.get("steps", 0) > 0:
        elapsed = max(0.8, time.time() - cur["at"])
        live["steps_per_s"] = round(cur["steps"] / elapsed, 1)
        live["decode_est"] = round(live["steps_per_s"] * _RATIO[0], 1)
    return {
        "ok": bool(props),
        "ts": time.time(),
        "uptime": time.time() - STARTED,
        "live": live,
        "busy": met.get("requests_processing", 0.0) > 0 or bool((slot or {}).get("is_processing")),
        "engine": {
            "alias": (props or {}).get("model_alias"),
            "name": model_name(props),
            "path": (props or {}).get("model_path"),
            "ftype": (props or {}).get("model_ftype"),
            "n_ctx": gen.get("n_ctx"),
            "slots": (props or {}).get("total_slots"),
            "modalities": (props or {}).get("modalities"),
            "speculative": bool((slots or [{}])[0].get("speculative", False)) if isinstance(slots, list) else False,
            "slot": slot,
            "slot_state": slots if isinstance(slots, list) else [],
        },
        "metrics": met,
        "gpu": gpu(),
        "history": hist,
        "current": cur,
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "Qwen4Console/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def _send(self, code, body, ctype="application/json; charset=utf-8", extra=None):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/api/state":
            return self._send(200, json.dumps(state()))
        if path == "/api/history":
            with _lock:
                payload = {"history": list(_history), "current": dict(_current) if _current else None}
            return self._send(200, json.dumps(payload))
        if path == "/api/ping":
            return self._send(200, json.dumps({"ok": True, "llama": LLAMA}))
        # static
        rel = "index.html" if path in ("/", "") else path.lstrip("/")
        full = os.path.normpath(os.path.join(HERE, rel))
        if not full.startswith(HERE) or not os.path.isfile(full):
            return self._send(404, json.dumps({"error": "not found"}))
        ctype = MIME.get(os.path.splitext(full)[1].lower(), "application/octet-stream")
        with open(full, "rb") as fh:
            self._send(200, fh.read(), ctype)

    def do_POST(self):
        path = urlparse(self.path).path
        if path != "/api/probe":
            return self._send(404, json.dumps({"error": "not found"}))
        try:
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(n) if n else b"{}"
        except Exception:
            body = b"{}"
        req = urllib.request.Request(LLAMA + "/v1/chat/completions", data=body,
                                     headers={"Content-Type": "application/json"})
        try:
            resp = urllib.request.urlopen(req, timeout=600)
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", "replace")[:2000]
            return self._send(exc.code, json.dumps({"error": detail}))
        except Exception as exc:
            return self._send(502, json.dumps({"error": str(exc)}))
        self.send_response(200)
        self.send_header("Content-Type", resp.headers.get("Content-Type", "text/event-stream"))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        # No Content-Length: the body is delimited by connection close, so the client
        # must not be left waiting for keep-alive framing (curl saw 0 bytes otherwise).
        self.send_header("Connection", "close")
        self.close_connection = True
        self.end_headers()
        try:
            while True:
                chunk = resp.read(2048)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            resp.close()


def main():
    # allow_reuse_address defaults to True on Windows, which lets two dashboards bind the
    # same port and silently answer each other's requests. Refuse instead.
    ThreadingHTTPServer.allow_reuse_address = False
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    threading.Thread(target=poller, name="metrics-poller", daemon=True).start()
    print("Qwen4 Console on http://127.0.0.1:%d  (engine %s)" % (PORT, LLAMA), flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
