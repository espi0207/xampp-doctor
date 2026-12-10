@echo off
REM Deshacer una reparacion: devuelve los archivos a como estaban (copias de _copias_reparacion).
cd /d "%~dp0"
net session >nul 2>&1
if errorlevel 1 (
  echo Pidiendo permisos de administrador...
  powershell -NoProfile -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { Write-Host 'Sin permisos de administrador no puedo seguir.'; Read-Host 'Pulsa Intro para salir' }"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0herramientas\xampp-doctor.ps1" -Modo deshacer %*
echo.
pause
