@echo off
title ZanCheck Local Bridge
echo Menjalankan ZanCheck Local Bridge di background (127.0.0.1:18791)...
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0local-bridge.ps1"
timeout /t 2 /nobreak >nul
start https://zancheck.zandev.id
