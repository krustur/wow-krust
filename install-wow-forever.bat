@echo off
setlocal EnableDelayedExpansion

REM Set this to your active WoW Forever installation path.
set "WOW_FOREVER_PATH=D:\Battle.net\World of Warcraft\_forever_"

set "REPO_DIR=%~dp0"
if "%REPO_DIR:~-1%"=="\" set "REPO_DIR=%REPO_DIR:~0,-1%"

set "SOURCE_ADDONS_DIR=%REPO_DIR%\addons"
set "TARGET_ADDONS_DIR=%WOW_FOREVER_PATH%\Interface\AddOns"

if not exist "%SOURCE_ADDONS_DIR%\" (
    echo [ERROR] Could not find addon sources at "%SOURCE_ADDONS_DIR%".
    exit /b 1
)

if not exist "%TARGET_ADDONS_DIR%" (
    echo [ERROR] Could not find WoW AddOns folder at "%TARGET_ADDONS_DIR%".
    echo [ERROR] Update WOW_FOREVER_PATH at the top of this file.
    exit /b 1
)

set "INSTALLED=0"
REM Every folder under addons\ that contains a .toc file is installed.
for /D %%A in ("%SOURCE_ADDONS_DIR%\*") do (
    if exist "%%A\%%~nxA.toc" (
        call :install "%%A" "%%~nxA" || exit /b 1
        set /a INSTALLED+=1
    ) else (
        echo [SKIP] "%%~nxA" has no %%~nxA.toc file.
    )
)

if "%INSTALLED%"=="0" (
    echo [ERROR] No addons found under "%SOURCE_ADDONS_DIR%".
    exit /b 1
)

echo [OK] %INSTALLED% addon(s) installed successfully.
exit /b 0

:install
set "SOURCE_ADDON_DIR=%~1"
set "ADDON_NAME=%~2"
set "TARGET_ADDON_DIR=%TARGET_ADDONS_DIR%\%ADDON_NAME%"

if exist "%TARGET_ADDON_DIR%" (
    echo Removing existing %ADDON_NAME% addon from "%TARGET_ADDON_DIR%"...
    rmdir /S /Q "%TARGET_ADDON_DIR%"
    if errorlevel 1 (
        echo [ERROR] Failed to remove existing addon directory.
        exit /b 1
    )
)

echo Installing %ADDON_NAME% addon to "%TARGET_ADDON_DIR%"...
xcopy "%SOURCE_ADDON_DIR%" "%TARGET_ADDON_DIR%\" /E /I /Y >nul
if errorlevel 2 (
    echo [ERROR] Copy failed for %ADDON_NAME%.
    exit /b 1
)
exit /b 0
