# Qwen4 Console

Local dashboard for the `llama.cpp` server on the RTX 3090 — the green sibling of the
NInfer Studio UI. `Qwen4-3090.bat` starts it and opens it in the browser; closing the
launcher window unloads both the engine and the dashboard.

```
webui/
  index.html   layout (Greek default, EN toggle)
  app.css      cards on the shared design tokens
  app.js       polling, live chart, probe panel
  tokens.css   palette/typography shared with the Studio (green accent)
  icons.svg    icon sprite
  fonts/       Outfit (OFL)
  server.py    stdlib backend, port 8098
```

## Run it

```
python server.py [dashboard_port] [llama_port]     # defaults: 8098 8099
```

The engine must be started with `--metrics`, otherwise `/metrics` does not exist and the
dashboard can only show the engine card.

## What the backend does

| Endpoint | Purpose |
|---|---|
| `GET /api/state` | `/props` + `/metrics` + `/slots` + `nvidia-smi` in one payload |
| `GET /api/history` | completed requests, newest first |
| `POST /api/probe` | streaming passthrough to `/v1/chat/completions` (no CORS) |
| `GET /` … | static files |

### Two quirks of the engine's metrics

1. **Token counters are published only when a request finishes.** `tokens_predicted_total`,
   `prompt_tokens_total`, the `*_seconds` gauges and the speculative-decode counters all
   jump at the end. The only live counter is `n_decode_total` (decode steps/s), so the live
   speed shown while generating is an estimate: `steps/s × tokens_per_step`, where
   `tokens_per_step` is an EMA learned from finished requests.
2. **`requests_processing` counts prompt processing only** and drops to 0 during decoding,
   while `n_busy_slots_per_decode` is a last-value gauge that stays at 1 forever. Neither is
   a usable "is it busy" signal on its own — the slot's `is_processing` is.

Rows in the history table are reconstructed from counter deltas on a 1 s poller thread that
runs in this process, so history keeps filling even when no browser is open. A row is closed
when the slot stops processing, or when a new prompt arrives after generated tokens.

## Notes

- `ThreadingHTTPServer.allow_reuse_address = False` on purpose: on Windows two dashboards
  could otherwise bind 8098 and silently answer each other's requests.
- The launcher kills a leftover dashboard by matching `server.py … 8098` in the command line.
  A venv `python.exe` is a stub that re-launches the real interpreter as its own child, so
  the watchdog cannot rely on ParentProcessId alone and also matches processes created
  before the launcher died.
