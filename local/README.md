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

## Picking a model

`F:\Projects\Models\START-MODEL.bat` lists every model set under `F:\Projects\Models`, says which
engine serves it, and starts that engine's own launcher. For this repo it exports `MODEL_GGUF`
(plus `MODEL_MTP` when an `mtp-*.gguf` sits next to the model, appended as `-md`), so the
launcher keeps its VRAM gate, dashboard and unload-on-close:

```
set MODEL_GGUF=F:\Projects\Models\Qwen4-35B-A3B-Heretic\Qwen4-35B-A3B-Heretic-IQ4_XS.gguf
local\Qwen4-3090.bat
```

## Rebuilding the engine

The fork's source changes with every sync; the binary does not. `build/bin` is a drop of
prebuilt binaries, not a CMake tree, so a rebuild configures its own folder:

```
cmake -S . -B build-cuda -G "Visual Studio 17 2022" -A x64 -DGGML_CUDA=ON ^
      -DCMAKE_CUDA_ARCHITECTURES=86 -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build build-cuda --config Release --target llama-server -j 8
```

Then copy `build-cuda\bin\Release\*` over `build\bin\` — do not delete the folder, the cublas
DLLs live there and CMake does not produce them. Keep the previous binaries as
`build\bin.old-<build>` until `llama-server.exe --version` reports the new build and the launcher
starts a model.

`build-cuda/`, `build/` are git-ignored, so each machine needs its own compile.
