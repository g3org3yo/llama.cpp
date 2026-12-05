#!/usr/bin/env bash
# Linux twin of Qwen4-3090.bat — same folder, same engine-flags.txt, same dashboard.
# Load the model, open the dashboard, and unload everything when this terminal closes.
#
#   ./qwen4-3090.sh            start (Ctrl+C or closing the terminal = unload)
#   ./qwen4-3090.sh --check    print what it resolved (binary, model, flags) and exit
#
# Model and binary paths are auto-detected; override with:
#   MODEL_GGUF=/path/to/model.gguf LLAMA_SERVER=/path/to/llama-server ./qwen4-3090.sh
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$HERE")"
PORT=8099
DPORT=8098
MINFREE=22700            # MiB of free VRAM required (IQ4_XS + 64k KV on a 24 GB card)
LOG="${XDG_CACHE_HOME:-$HOME/.cache}/qwen4_console.log"

say() { printf '%s\n' "$*"; }
fail() { printf '[!] %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- engine binary
LLAMA="${LLAMA_SERVER:-}"
if [ -z "$LLAMA" ]; then
    for c in "$ROOT/build/bin/llama-server" \
             "$HOME/llama.cpp/build/bin/llama-server" \
             "$HOME/llama.cpp/build/bin/llama-server.exe" \
             /usr/local/bin/llama-server /usr/bin/llama-server; do
        [ -x "$c" ] && { LLAMA="$c"; break; }
    done
fi
[ -n "$LLAMA" ] || LLAMA="$(command -v llama-server 2>/dev/null || true)"
[ -n "$LLAMA" ] && [ -x "$LLAMA" ] || fail "llama-server not found. Set LLAMA_SERVER=/path/to/llama-server"

# --------------------------------------------------------------------- the model
MODEL_REL="Projects/Models/Qwen4-35B/UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf"
MODEL="${MODEL_GGUF:-}"
if [ -z "$MODEL" ]; then
    # Windows volumes seen from Linux: /mnt/<drive>, /run/media/<user>/<label>, ...
    for root in /mnt/f /mnt/F /mnt/win_f /mnt/windows/F /media/"$USER"/f /run/media/"$USER"/f; do
        [ -f "$root/$MODEL_REL" ] && { MODEL="$root/$MODEL_REL"; break; }
    done
fi
if [ -z "$MODEL" ]; then
    MODEL="$(find /mnt /media /run/media -maxdepth 6 -name "$(basename "$MODEL_REL")" -print -quit 2>/dev/null)"
fi
[ -n "$MODEL" ] && [ -f "$MODEL" ] || fail "model not found under /mnt or /run/media. Set MODEL_GGUF=/path/to/gguf"

# ---------------------------------------------------------------- engine flags
[ -f "$HERE/engine-flags.txt" ] || fail "missing $HERE/engine-flags.txt (shared with the Windows launcher)"
FLAGS_STR="$(tr -d '\r\n' < "$HERE/engine-flags.txt")"
[ -n "$FLAGS_STR" ] || fail "$HERE/engine-flags.txt is empty"
read -r -a FLAGS <<< "$FLAGS_STR"

# ------------------------------------------------------------------- VRAM gate
free_mib="$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')"
[ -n "$free_mib" ] || fail "nvidia-smi reported nothing (driver not loaded?)"

if [ "${1:-}" = "--check" ]; then
    say "engine : $LLAMA"
    say "model  : $MODEL"
    say "flags  : ${FLAGS[*]}"
    say "free   : ${free_mib} MiB (needs ${MINFREE})"
    say "python : $(command -v python3 || echo MISSING)"
    exit 0
fi

say "============================================================"
say "  Qwen4-35B-A3B  (UD-IQ4_XS)   llama.cpp   64k ctx"
say "  Close this terminal  ==>  model unloads, VRAM is freed"
say "============================================================"
say ""
say "[i] Free VRAM: ${free_mib} MiB   (model needs ~22.6 GB)"
if [ "$free_mib" -lt "$MINFREE" ]; then
    say ""
    fail "not enough free VRAM - something else owns the GPU (game, browser, another model). Nothing was loaded."
fi

# ------------------------------------------------------------ stale processes
pkill -f "llama-server.*--port ${PORT}" 2>/dev/null && { say "[i] stopped a previous llama-server"; sleep 2; }
pkill -f "server\.py ${DPORT} ${PORT}"  2>/dev/null

# ------------------------------------------------------------------- dashboard
DASH_PID=""
ENGINE_PID=""
if command -v python3 >/dev/null 2>&1; then
    mkdir -p "$(dirname "$LOG")"
    python3 "$HERE/webui/server.py" "$DPORT" "$PORT" >"$LOG" 2>&1 &
    DASH_PID=$!
    say "[i] Dashboard: http://127.0.0.1:${DPORT}   (log: $LOG)"
else
    say "[i] Note: python3 not found - dashboard skipped."
fi

cleanup() {
    trap - EXIT INT TERM HUP
    say ""
    say "[*] Shutting down - unloading the model..."
    [ -n "$ENGINE_PID" ] && kill "$ENGINE_PID" 2>/dev/null
    pkill -f "llama-server.*--port ${PORT}" 2>/dev/null
    [ -n "$DASH_PID" ] && kill "$DASH_PID" 2>/dev/null
    pkill -f "server\.py ${DPORT} ${PORT}" 2>/dev/null
    sleep 1
    say "[*] GPU now:"
    nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv 2>/dev/null
}
trap cleanup EXIT INT TERM HUP

# ---------------------------------------------------- open the browser when hot
(
    for _ in $(seq 1 240); do
        if curl -fsS "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
            xdg-open "http://127.0.0.1:${DPORT}" >/dev/null 2>&1 || true
            break
        fi
        sleep 0.7
    done
) &

say "[i] API base : http://127.0.0.1:${PORT}/v1"
say "[i] Raw UI   : http://127.0.0.1:${PORT}     (the built-in one)"
say "[i] Loading... first answer takes ~15-25 s."
say "------------------------------------------------------------"

"$LLAMA" -m "$MODEL" "${FLAGS[@]}" --host 127.0.0.1 --port "$PORT" -np 1 &
ENGINE_PID=$!
wait "$ENGINE_PID"
say ""
say "[*] Server stopped - unloading..."
