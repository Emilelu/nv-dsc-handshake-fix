@echo off
setlocal enabledelayedexpansion
title nv-dsc-handshake-fix - APPLY from PE
echo ============================================
echo  nv-dsc-handshake-fix  APPLY
echo  Run from WinPE / recovery environment
echo ============================================
echo.

set "SYS="
for %%D in (C D E F G H I J K L M) do (
  if exist "%%D:\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys" (
    set "SYS=%%D:"
  )
)
if not defined SYS (
  echo ERROR: NVIDIA driver store not found on any drive.
  echo Mount the Windows volume first.
  pause
  exit /b 1
)

echo System drive : %SYS%
set "DST=%SYS%\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys"
set "SRC=%~dp0..\nvlddmkm.sys.PATCHED"

if not exist "%SRC%" (
  echo ERROR: %SRC% missing
  echo Put your signed patched driver next to this folder as nvlddmkm.sys.PATCHED
  pause
  exit /b 1
)

for /f "tokens=*" %%H in ('powershell -NoProfile -Command "(Get-FileHash '%SRC%' -Algorithm MD5).Hash"') do set "SRCMD5=%%H"
echo Source       : %SRC%
echo Source MD5   : %SRCMD5%
echo Target       : %DST%
echo.

for %%A in ("%DST%") do echo current size: %%~zA
for %%A in ("%SRC%") do echo patch size  : %%~zA
echo.

if not exist "%~dp0..\nvlddmkm.sys.ORIGINAL" (
  echo Backing up current driver...
  copy /y "%DST%" "%~dp0..\nvlddmkm.sys.ORIGINAL" >nul
)

echo Copying patched driver...
copy /y "%SRC%" "%DST%"
if errorlevel 1 (
  echo Retrying after ownership fix...
  takeown /f "%DST%" >nul 2>&1
  icacls "%DST%" /grant *S-1-1-0:F >nul 2>&1
  copy /y "%SRC%" "%DST%"
)
if errorlevel 1 (
  echo FAILED. Copy manually.
  pause
  exit /b 1
)

echo.
for %%A in ("%DST%") do echo target size now: %%~zA
echo.
echo DONE. Reboot normally.
echo If it boots black: run rollback.bat from PE.
pause
