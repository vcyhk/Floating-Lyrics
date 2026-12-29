@echo off
rem Starts Floating Lyrics without leaving a console window open.
rem Windows marks files from a downloaded ZIP, and PowerShell then refuses to run the script.
(findstr /r "ZoneId=[34]" < "%~dp0FloatingLyrics.ps1:Zone.Identifier") >nul 2>&1 && goto blocked
start "" conhost.exe powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "%~dp0FloatingLyrics.ps1"
exit /b 0

:blocked
echo Windows is blocking Floating Lyrics because it was downloaded.
echo.
echo Right-click the ZIP you downloaded, choose Properties, tick Unblock and press OK.
echo Then extract it again and start this file from the new folder.
echo.
pause
exit /b 1
