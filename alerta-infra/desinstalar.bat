@echo off
taskkill /im AlertaInfra.exe /f >nul 2>&1
timeout /t 1 >nul
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v AlertaInfra /f >nul 2>&1
rmdir /s /q "%LOCALAPPDATA%\AlertaInfra"
echo Alerta Infra removido.
timeout /t 4 >nul
