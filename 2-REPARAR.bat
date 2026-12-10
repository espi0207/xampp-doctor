@echo off
REM Reparacion de XAMPP: diagnostica, arregla con copias de seguridad y vuelve a comprobar.
cd /d "%~dp0"
net session >nul 2>&1
if errorlevel 1 (
  echo Pidiendo permisos de administrador...
  powershell -NoProfile -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { Write-Host 'Sin permisos de administrador no puedo seguir.'; Read-Host 'Pulsa Intro para salir' }"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0herramientas\xampp-doctor.ps1" -Modo reparar %*
echo.
pause
