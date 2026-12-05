# qwen4-watchdog.ps1
# Helper for Qwen4-3090.bat - DO NOT run by hand.
# The .bat starts this hidden. It waits until the launcher's own cmd.exe dies
# (window closed with X, Ctrl+C, crash - anything), then force-kills the
# children that belonged to that dead cmd - llama-server and the dashboard
# python - so VRAM is freed and port 8098 is released.
#
# It only kills a server whose ParentProcessId is the dead cmd, so starting the
# .bat again straight away can never hit the new instance.

$ErrorActionPreference = 'SilentlyContinue'

# our parent = the cmd.exe that launched us via `start`
$ppid = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
if (-not $ppid) { exit 0 }

while (Get-Process -Id $ppid -ErrorAction SilentlyContinue) {
    Start-Sleep -Milliseconds 800
}

# Parent gone. A venv python.exe is only a stub that re-launches the real
# interpreter as its own child, so the dashboard's ParentProcessId is NOT the
# launcher cmd - matching on it alone leaves port 8098 held forever.
# So: llama-server by parent, and any dashboard python that matches by command
# line *and* was created before the launcher died. A dashboard started by a
# fresh run was created after this moment, so a relaunch never gets hit.
$diedAt = Get-Date
Start-Sleep -Milliseconds 400

Get-CimInstance Win32_Process |
    Where-Object {
        ($_.Name -eq 'llama-server.exe' -and $_.ParentProcessId -eq $ppid) -or
        ($_.Name -like 'python*' -and $_.CommandLine -match 'server\.py.*8098' -and $_.CreationDate -lt $diedAt)
    } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
