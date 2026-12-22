@echo off
rem ============================================================
rem  Dogruluk v0.1.2 - demarrage rapide Windows (portable)
rem  Double-cliquez ce fichier (ou scripts\run_windows.bat).
rem  Necessite Python 3.10+ (https://python.org, cocher
rem  "Add python.exe to PATH").
rem ============================================================
cd /d "%~dp0"
if not exist "app\main.py" if exist "..\app\main.py" cd /d "%~dp0.."

set "PORT=8000"
if exist "port.txt" set /p PORT=<port.txt
if "%PORT%"=="" set "PORT=8000"
set "VDF_PORT=%PORT%"

where python >nul 2>nul
if errorlevel 1 (
    echo [ERREUR] Python n'est pas installe ou pas dans le PATH.
    echo Installez-le depuis https://www.python.org/downloads/
    pause
    exit /b 1
)

if not exist ".venv" (
    echo [1/3] Creation de l'environnement virtuel...
    python -m venv .venv
)

echo [2/3] Installation des dependances...
".venv\Scripts\python" -m pip install --no-cache-dir -q -r requirements.txt

echo [3/3] Demarrage de Dogruluk v0.1.2 sur http://localhost:%PORT%
echo (Fermez cette fenetre pour arreter le serveur.)
if not defined VDF_SILENT start "" "http://localhost:%PORT%"
".venv\Scripts\python" -m uvicorn app.main:app --host 127.0.0.1 --port %PORT%
