@echo off
setlocal DisableDelayedExpansion
if not defined HOME set "HOME=%USERPROFILE%"
set "VIBE_BASH="
for /f "delims=" %%G in ('git.exe --exec-path 2^>nul') do set "VIBE_BASH=%%G\..\..\..\bin\bash.exe"
if not defined VIBE_BASH goto missing
if not exist "%VIBE_BASH%" goto missing
for %%B in ("%VIBE_BASH%") do set "PATH=%%~dpB..\usr\bin;%PATH%"
set "VIBE_SCRIPT=%~dp0install.sh"
"%VIBE_BASH%" --noprofile --norc "%VIBE_SCRIPT:\=/%" %*
exit /b %errorlevel%

:missing
echo Git for Windows is required. Run install.sh from Git Bash or add git.exe to PATH. 1>&2
exit /b 1
