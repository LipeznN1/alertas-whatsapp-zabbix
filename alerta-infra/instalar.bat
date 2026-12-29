@echo off
chcp 65001 >nul
set DEST=%LOCALAPPDATA%\AlertaInfra
echo Instalando o Alerta Infra em %DEST% ...

taskkill /im AlertaInfra.exe /f >nul 2>&1
timeout /t 1 >nul
if not exist "%DEST%" mkdir "%DEST%"
copy /y "%~dp0AlertaInfra.exe" "%DEST%\" >nul || goto erro

rem Mantem a configuracao se ja estava instalado
if not exist "%DEST%\config.ini" copy "%~dp0config.ini" "%DEST%\" >nul

rem Tira o bloqueio de "arquivo baixado da internet"
powershell -NoProfile -Command "Get-ChildItem '%DEST%' | Unblock-File" >nul 2>&1

rem Abre sozinho quando o usuario entra no Windows
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v AlertaInfra /t REG_SZ /d "\"%DEST%\AlertaInfra.exe\"" /f >nul

start "" "%DEST%\AlertaInfra.exe" /instalado
echo.
echo Pronto! O icone fica ao lado do relogio.
timeout /t 5 >nul
exit /b 0

:erro
echo.
echo Nao consegui copiar o AlertaInfra.exe. Extraia o .zip antes de rodar o instalar.bat.
pause
exit /b 1
