@echo off
setlocal EnableExtensions
title Qwen4-35B-A3B  ^|  close this window = unload + free VRAM

REM ============================================================
REM  Qwen4-35B-A3B (UD-IQ4_XS) on llama.cpp - RTX 3090 24GB
REM  One file: double-click to load, close the window to unload.
REM  Measured: 120-156 tok/s decode, ~3.2k tok/s prefill @ 64k ctx.
REM  Do NOT add -ot per_layer_token_embd=CPU (7 tok/s + CUDA crash)
REM  and do NOT add --lazy-mode on (pages every weight from disk).
REM ============================================================

REM  Everything in this folder is ours. The rest of the repo is upstream llama.cpp;
REM  see local\README.md for how it is synced. Never edit upstream files for local needs.
set "HERE=%~dp0"
set "ROOT=%~dp0.."
set "LLAMA=%ROOT%\build\bin\llama-server.exe"
set "MODEL=F:\Projects\Models\Qwen4-35B\UD-IQ4_XS\Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf"
REM  A model chosen in the menu (F:\Projects\Models\START-MODEL.bat) overrides the default.
if defined MODEL_GGUF set "MODEL=%MODEL_GGUF%"
if not defined MODEL_LABEL set "MODEL_LABEL=Qwen4-35B-A3B  (UD-IQ4_XS)"
title %MODEL_LABEL%  ^|  close this window = unload + free VRAM
set "WATCH=%HERE%qwen4-watchdog.ps1"
set "DASH=%HERE%webui\server.py"
set "PORT=8099"
set "DPORT=8098"
set "MINFREE=22700"

REM Engine flags live in ONE file so the Linux launcher (qwen4-3090.sh) runs the same
REM configuration. Edit local\engine-flags.txt, not this section.
if not exist "%HERE%engine-flags.txt" goto noflags
set "FLAGS="
set /p FLAGS=<"%HERE%engine-flags.txt"
if not defined FLAGS goto noflags
REM  Some quantizations ship the MTP head as a separate file (Heretic does): -md points at it.
if defined MODEL_MTP set FLAGS=%FLAGS% -md "%MODEL_MTP%"

echo ============================================================
echo   %MODEL_LABEL%   ^|   llama.cpp   64k ctx
echo   Close this window  ==^>  model unloads, VRAM is freed
echo ============================================================
echo.

if not exist "%LLAMA%" (echo [!] Missing server: %LLAMA% & goto fail)
if not exist "%MODEL%" (echo [!] Missing model : %MODEL% & goto fail)

REM --- kill any stale instance so VRAM is really ours ---
REM (full path: git-bash/MSYS puts its own find.exe on PATH and it rejects /I)
tasklist /FI "IMAGENAME eq llama-server.exe" 2>nul | "%SystemRoot%\System32\find.exe" /I "llama-server.exe" >nul
if not errorlevel 1 (
    echo [i] Stopping a previously running llama-server...
    taskkill /F /IM llama-server.exe >nul 2>&1
    timeout /t 2 /nobreak >nul
)

REM --- stop a dashboard left over from an earlier run (it holds port %DPORT%) ---
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'python*' -and $_.CommandLine -match 'server\.py.*%DPORT%' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }" 2>nul

REM --- VRAM gate: refuses to load into a GPU a game/browser already owns ---
set "FREE="
nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits > "%TEMP%\qwen4_vram.txt" 2>nul
set /p FREE=<"%TEMP%\qwen4_vram.txt"
set "FREE=%FREE: =%"
if not defined FREE (echo [!] nvidia-smi returned nothing - is the driver OK? & goto fail)
echo [i] Free VRAM: %FREE% MiB   (model needs ~22.6 GB)
if %FREE% LSS %MINFREE% (
    echo.
    echo [!] Not enough free VRAM. Something else is using the GPU
    echo     ^(game, browser with hardware acceleration, another model^).
    echo     Close it and run again - nothing was loaded.
    goto fail
)

REM --- hidden watchdog: unloads the model even if the window is closed with X ---
if exist "%WATCH%" (
    start "" /min powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%WATCH%"
) else (
    echo [i] Note: %WATCH% not found - close the window with Ctrl+C instead of X.
)

REM --- start our dashboard first: it shows "offline" until the engine answers ---
REM Launched fully hidden (no console window of its own); output goes to a log file.
if exist "%DASH%" (
    where python >nul 2>&1
    if not errorlevel 1 (
        start "" /min powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command "Start-Process -WindowStyle Hidden -FilePath 'python' -ArgumentList '\"%DASH%\" %DPORT% %PORT%' -RedirectStandardOutput '%TEMP%\qwen4_console.log' -RedirectStandardError '%TEMP%\qwen4_console.err'"
        echo [i] Dashboard: http://127.0.0.1:%DPORT%
    ) else (
        echo [i] Note: python not on PATH - dashboard skipped.
    )
) else (
    echo [i] Note: %DASH% not found - dashboard skipped.
)

REM --- open the dashboard as soon as the engine answers ---
start "" /min powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command "for($i=0;$i -lt 240;$i++){try{$r=Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:%PORT%/health' -TimeoutSec 2; if($r.StatusCode -eq 200){Start-Process 'http://127.0.0.1:%DPORT%'; break}}catch{}; Start-Sleep -Milliseconds 700}"

echo [i] Dashboard: http://127.0.0.1:%DPORT%   ^(opens by itself when ready^)
echo [i] API base : http://127.0.0.1:%PORT%/v1
echo [i] Raw UI   : http://127.0.0.1:%PORT%     ^(the built-in one^)
echo [i] Loading... first answer takes ~15-25 s.
echo ------------------------------------------------------------
echo.

"%LLAMA%" -m "%MODEL%" %FLAGS% --host 127.0.0.1 --port %PORT% -np 1

REM ---- reached when the server stops on its own (Ctrl+C = graceful) ----
echo.
echo [*] Server stopped - unloading...
taskkill /F /IM llama-server.exe >nul 2>&1
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'python*' -and $_.CommandLine -match 'server\.py.*%DPORT%' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }" 2>nul
timeout /t 2 /nobreak >nul
echo [*] GPU now:
nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv
echo [*] Done - you can close this window.
timeout /t 6 >nul
exit /b 0

:noflags
echo [!] local\engine-flags.txt is missing or empty - it holds the llama-server flags.
goto fail

:fail
echo.
pause
exit /b 1
