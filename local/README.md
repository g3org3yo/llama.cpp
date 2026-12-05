# local/ — everything that is ours

This folder is the only part of the repo we own. Everything outside it is upstream
[llama.cpp](https://github.com/ggml-org/llama.cpp) and stays byte-identical to it.

```
local/
  Qwen4-3090.bat        Windows launcher: load, dashboard, unload on close
  qwen4-3090.sh         Linux twin (CachyOS): same folder, same flags, same behaviour
  engine-flags.txt      the llama-server flags, shared by both launchers — edit here only
  qwen4-watchdog.ps1    Windows: unloads llama-server + dashboard when the launcher dies
  sync-upstream.bat     pull upstream llama.cpp, keep local/ on top
  webui/                "Qwen4 Console" dashboard (stdlib only, port 8098)
```

Because upstream never creates a `local/` directory, an upstream update can never
touch these files and a merge can never conflict here.

## Windows 11 and CachyOS, same folder

The repo sits on the shared disk, so both systems run the same `local/`:

| | Windows 11 | CachyOS |
|---|---|---|
| start | `local\Qwen4-3090.bat` | `./local/qwen4-3090.sh` |
| unload | close the window | close the terminal / Ctrl+C |
| engine | `build/bin/llama-server.exe` | `build/bin/llama-server`, `$HOME/llama.cpp/...`, `command -v` |
| model | `F:\Projects\Models\...` | auto-detected under `/mnt/f`, `/run/media/$USER/...` |

Overrides when detection misses: `MODEL_GGUF=/path.gguf LLAMA_SERVER=/path/llama-server ./local/qwen4-3090.sh`,
and `./local/qwen4-3090.sh --check` prints what it resolved without loading anything.

Line endings are pinned in `local/.gitattributes` (`.bat`/`.ps1` = CRLF, `.sh`/`.py`/`.txt` = LF):
a `.sh` checked out with CRLF dies on Linux with `$'\r': command not found`.

## Branches

| branch | contents | who updates it |
|---|---|---|
| `master` | pure upstream llama.cpp | `git fetch upstream && git merge --ff-only upstream/master`, or GitHub's "Sync fork" button |
| `icarus` | `master` + one commit with `local/` | rebased onto `master` by `sync-upstream.bat` |

Work on `icarus`. Nothing of ours is ever committed to `master`.

## Updating

```
local\sync-upstream.bat                 # fetch + fast-forward master + rebase icarus
local\sync-upstream.bat --rebuild       # ... and rebuild llama-server.exe
```

If the rebase ever stops, our commit only adds files under `local/`, so the fix is
`git rebase --skip` or `git checkout --theirs local/` — never edit upstream files to
resolve it.

## Rebuilding the engine

The fork's source changes with every sync; the binary does not. After a sync that
touches CUDA/ggml code:

```
cmake --build build --config Release -j --target llama-server
```

`build/` is git-ignored, so each machine needs its own compile.
