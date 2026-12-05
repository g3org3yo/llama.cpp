@echo off
setlocal EnableExtensions
title llama.cpp sync  ^|  pull official, keep local\
set "UPSTREAM=https://github.com/ggml-org/llama.cpp.git"
set "BRANCH=icarus"

cd /d "%~dp0.."
if errorlevel 1 goto nopath
where git >nul 2>&1
if errorlevel 1 goto nogit

echo ============================================================
echo   llama.cpp  ^|  pull official, keep local\
echo ============================================================
echo.

git remote get-url upstream >nul 2>&1
if errorlevel 1 (
    echo [i] adding remote "upstream" = ggml-org/llama.cpp
    git remote add upstream "%UPSTREAM%"
)

REM rebase needs a committer identity; a bare machine has none and the rebase dies
git config user.name >nul 2>&1
if errorlevel 1 git config user.name "g3org3yo"
git config user.email >nul 2>&1
if errorlevel 1 git config user.email "g3org3yo@users.noreply.github.com"

REM untracked files are fine; tracked edits are not ours to rebase.
REM (filesize test: "for /f" over git status missed lines that start with a space)
git status --porcelain --untracked-files=no > "%TEMP%\qwen4_sync_dirty.txt" 2>nul
for %%f in ("%TEMP%\qwen4_sync_dirty.txt") do if %%~zf GTR 0 goto dirty

REM First switch to our branch. Checking master out would DELETE local\ (it only
REM exists on this branch) and leave the launcher missing if anything fails.
git checkout -q %BRANCH%
if errorlevel 1 goto nobranch

echo [i] Fetching ggml-org/llama.cpp ...
REM one refspec only: a full fetch floods the window with every upstream topic branch.
REM master is updated in place while it is NOT checked out, so nothing on disk moves.
git fetch upstream +refs/heads/master:refs/heads/master
if errorlevel 1 goto fetchfail

echo [i] Rebasing %BRANCH% onto master ...
git rebase master
if errorlevel 1 goto rebasefail

echo.
echo [*] Up to date: %BRANCH% = official master + local\
for /f "delims=" %%i in ('git log -1 --format^="%%h  %%ad  %%s" --date^=short') do echo       %%i
if not exist build\bin\llama-server.exe goto noengine
for /f "tokens=2,*" %%a in ('build\bin\llama-server.exe --version ^| "%SystemRoot%\System32\findstr.exe" /C:"version:"') do echo [*] Engine : %%a %%b
echo [i] The engine binary does not follow the source. For a newer one replace build\bin
echo     with the latest CUDA release zip from github.com/ggml-org/llama.cpp/releases
goto done

:noengine
echo [i] No build\bin\llama-server.exe - download the CUDA release zip.

:done
echo.
echo [*] Launch with local\Qwen4-3090.bat
timeout /t 10 >nul
exit /b 0

:nopath
echo [!] cannot cd to the repo root
goto fail
:nogit
echo [!] git is not on PATH
goto fail
:dirty
echo [!] Uncommitted changes in tracked files. Commit or stash them first:
git status --short
goto fail
:nobranch
echo [!] branch %BRANCH% is missing - check: git branch -a
goto fail
:fetchfail
echo [!] Fetch from upstream failed (network?).
goto fail
:rebasefail
echo.
echo [!] Rebase stopped. Nothing of ours exists outside local\, so the fix is:
echo       git rebase --skip            (or: git checkout --theirs local)
echo     then run this file again. Never edit upstream files to resolve a conflict.
echo.
git status --short
goto fail
:fail
echo.
pause
exit /b 1
