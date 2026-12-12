@echo off
setlocal
title nv-dsc-handshake-fix - ROLLBACK (PE)
echo ============================================
echo  nv-dsc-handshake-fix  ROLLBACK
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
  echo ERROR: NVIDIA driver store not found.
  pause
  exit /b 1
)

echo System drive : %SYS%
set "DST=%SYS%\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys"
set "SRC=%~dp0..\nvlddmkm.sys.ORIGINAL"

if not exist "%SRC%" (
  echo ERROR: %SRC% missing - cannot restore.
  pause
  exit /b 1
)

echo Restoring original driver...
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
for %%A in ("%DST%") do echo target size: %%~zA  (original should be 120332520)
echo.
echo DONE. Reboot.
echo After booting Windows, run as admin:
echo   bcdedit /set testsigning off
echo   bcdedit /set nointegritychecks off
pause
