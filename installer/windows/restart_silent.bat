@echo off
rem Redemarrage silencieux apres une mise a jour automatique (sans ouvrir le navigateur).
set "VDF_SILENT=1"
call "%~dp0run_portable.bat"
