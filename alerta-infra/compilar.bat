@echo off
rem Compila o AlertaInfra.exe com o compilador C# que ja vem no Windows (.NET Framework 4)
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
"%CSC%" /nologo /target:winexe /optimize+ /codepage:65001 /win32manifest:"%~dp0app.manifest" /out:"%~dp0AlertaInfra.exe" /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Core.dll "%~dp0AlertaInfra.cs"
