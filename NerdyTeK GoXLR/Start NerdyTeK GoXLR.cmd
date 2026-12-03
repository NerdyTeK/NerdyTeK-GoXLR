@echo off
rem Starts NerdyTeK GoXLR. Double-click me.
rem It opens in PREVIEW: it shows a copy of your saved profile and cannot change your sound.
where conhost.exe >nul 2>nul && (
  start "" conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0NerdyTeK GoXLR.ps1"
) || (
  start "" powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0NerdyTeK GoXLR.ps1"
)
