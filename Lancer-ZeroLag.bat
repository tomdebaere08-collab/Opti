@echo off
rem Lance ZeroLag (la fenetre de confirmation administrateur va s'ouvrir)
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0ZeroLag.ps1"
