@echo off
REM ===========================================================================
REM  purge.cmd - housekeeping for one database (Commvault post step)
REM ---------------------------------------------------------------------------
REM  Usage:
REM     purge.cmd <SID> [-root <backup_root>] [-par <parfile>]
REM
REM  Run it after Commvault has copied the backup folders, so only files
REM  already on tape/disk library are removed. Steps:
REM     1. RMAN: crosscheck, delete obsolete (recovery window of
REM        RMAN_RETENTION_DAYS), delete expired
REM     2. expdp: delete run folders older than EXPDP_RETENTION_DAYS
REM     3. Catalog: re-check every AVAILABLE/PARTIAL row of this SID and mark
REM        it PURGED (no files left) or PARTIAL (some files left)
REM     4. Logs: delete this SID's logs older than LOG_RETENTION_DAYS
REM     5. Catalog files older than CATALOG_RETENTION_DAYS are deleted, but
REM        only when none of their rows is still AVAILABLE or PARTIAL
REM  Every step runs even if an earlier one failed. Exit code 7 if any failed.
REM ===========================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
set "LIB=%~dp0common.cmd"
set "JOB_METHOD=PURGE"
set "JOB_TYPE=all"
set "RC=0"
set "MSG="
set "WARN_MSG="
set "BACKUP_DIR="
set "FAILED_STEPS="

REM ---- Arguments, parfile, environment --------------------------------------
call "%LIB%" :parse_args %*
if not defined ARG_SID (
    set "RC=2"
    set "MSG=Usage: purge.cmd SID [-root dir] [-par file]"
    goto finish
)
call "%LIB%" :init
if errorlevel 1 goto finish
call "%LIB%" :now
if errorlevel 1 goto finish
set "PURGE_DT=%NOW_DT%"

call :purge_rman
call :purge_expdp
call :refresh_catalog
call :purge_logs
call :purge_catalog_files

if defined FAILED_STEPS (
    set "RC=7"
    set "MSG=Purge steps failed:%FAILED_STEPS%"
)

:finish
call "%LIB%" :cleanup
call "%LIB%" :summary
endlocal & exit /b %RC%


REM ===========================================================================
REM 1. RMAN retention (needs the database mounted or open)
REM ===========================================================================
:purge_rman
call "%LIB%" :log INFO "Step 1: RMAN purge, recovery window %RMAN_RETENTION_DAYS% days"
call "%LIB%" :resolve_sid
if errorlevel 1 goto _pr_fail
call "%LIB%" :db_query DB_STATUS "select status from v$instance"
if errorlevel 1 goto _pr_fail
if /i "%DB_STATUS%"=="OPEN" goto _pr_run
if /i "%DB_STATUS%"=="MOUNTED" goto _pr_run
call "%LIB%" :log ERROR "Database is %DB_STATUS%. RMAN purge needs it mounted or open"
goto _pr_fail

:_pr_run
REM Without a recovery catalog RMAN only remembers backups for
REM control_file_record_keep_time days. Warn when that is too short.
call "%LIB%" :db_query KEEP_TIME "select value from v$parameter where name='control_file_record_keep_time'"
if defined KEEP_TIME if %KEEP_TIME% LSS %RMAN_RETENTION_DAYS% (
    set "WARN_MSG=control_file_record_keep_time=%KEEP_TIME% is below RMAN_RETENTION_DAYS=%RMAN_RETENTION_DAYS%"
    call "%LIB%" :log WARN "control_file_record_keep_time is %KEEP_TIME%, lower than the retention"
)
set "RCV=%TMP_BASE%_purge.rcv"
> "%RCV%" echo run {
>>"%RCV%" echo   allocate channel c1 device type disk;
>>"%RCV%" echo   crosscheck backup;
>>"%RCV%" echo   crosscheck archivelog all;
>>"%RCV%" echo   delete noprompt obsolete recovery window of %RMAN_RETENTION_DAYS% days;
>>"%RCV%" echo   delete noprompt expired backup;
>>"%RCV%" echo   release channel c1;
>>"%RCV%" echo }
>>"%RCV%" echo exit;
call "%LIB%" :run_rman "%RCV%"
if errorlevel 1 goto _pr_fail
exit /b 0
:_pr_fail
if defined MSG call "%LIB%" :log ERROR "%MSG%"
set "FAILED_STEPS=%FAILED_STEPS% RMAN"
set "MSG="
set "RC=0"
exit /b 0


REM ===========================================================================
REM 2. expdp retention: remove whole run folders older than N days
REM ===========================================================================
:purge_expdp
set "_dp=%BACKUP_ROOT%\expdp\%ARG_SID%"
call "%LIB%" :log INFO "Step 2: expdp purge in %_dp%, older than %EXPDP_RETENTION_DAYS% days"
if not exist "%_dp%\" exit /b 0
for /f "delims=" %%F in ('forfiles /p "%_dp%" /d -%EXPDP_RETENTION_DAYS% /c "cmd /c if @isdir==TRUE echo @path" 2^>nul') do call :_pe_delete %%F
exit /b 0
:_pe_delete
call "%LIB%" :log INFO "Deleting expdp folder %~1"
rd /s /q "%~1"
if exist "%~1\" (
    call "%LIB%" :log ERROR "Could not delete %~1"
    set "FAILED_STEPS=%FAILED_STEPS% EXPDP"
)
exit /b 0


REM ===========================================================================
REM 3. Catalog refresh: check that the files of each available run still exist
REM ===========================================================================
:refresh_catalog
call "%LIB%" :log INFO "Step 3: catalog availability check"
for %%C in ("%CATALOG_DIR%\%ARG_SID%_catalog_*.csv") do call :_rc_file "%%~fC"
exit /b 0

:_rc_file
set "_cf=%~1"
set "_changed=0"
type nul > "%_cf%.tmp"
for /f "usebackq tokens=1-16 delims=," %%a in ("%_cf%") do (
    set "C1=%%a"
    set "C2=%%b"
    set "C3=%%c"
    set "C4=%%d"
    set "C5=%%e"
    set "C6=%%f"
    set "C7=%%g"
    set "C8=%%h"
    set "C9=%%i"
    set "C10=%%j"
    set "C11=%%k"
    set "C12=%%l"
    set "C13=%%m"
    set "C14=%%n"
    set "C15=%%o"
    set "C16=%%p"
    call :_rc_row
)
if "%_changed%"=="1" (
    move /y "%_cf%.tmp" "%_cf%" >nul
    call "%LIB%" :log INFO "Updated %_cf%"
) else (
    del /q "%_cf%.tmp" >nul 2>&1
)
exit /b 0

:_rc_row
if "%C1%"=="RUN_ID" goto _rc_write
if /i "%C13%"=="AVAILABLE" goto _rc_check
if /i "%C13%"=="PARTIAL" goto _rc_check
goto _rc_write
:_rc_check
call "%LIB%" :dir_summary "%C10%"
if "%SUM_FILES%"=="0" goto _rc_purged
if %SUM_FILES% GEQ %C11% goto _rc_write
if /i "%C13%"=="PARTIAL" goto _rc_write
set "C13=PARTIAL"
set "C14=%PURGE_DT%"
set "_changed=1"
call "%LIB%" :log INFO "%C1% is now PARTIAL: %SUM_FILES% of %C11% files left"
goto _rc_write
:_rc_purged
set "C13=PURGED"
set "C14=%PURGE_DT%"
set "_changed=1"
if exist "%C10%\" rd "%C10%" >nul 2>&1
call "%LIB%" :log INFO "%C1% is now PURGED"
:_rc_write
>>"%_cf%.tmp" echo %C1%,%C2%,%C3%,%C4%,%C5%,%C6%,%C7%,%C8%,%C9%,%C10%,%C11%,%C12%,%C13%,%C14%,%C15%,%C16%
exit /b 0


REM ===========================================================================
REM 4. Log retention for this SID
REM ===========================================================================
:purge_logs
call "%LIB%" :log INFO "Step 4: deleting logs older than %LOG_RETENTION_DAYS% days"
forfiles /p "%LOG_DIR%\%ARG_SID%" /m *.log /d -%LOG_RETENTION_DAYS% /c "cmd /c del /q @path" >nul 2>&1
REM Also remove empty RMAN run folders left after delete obsolete
if exist "%BACKUP_ROOT%\rman\%ARG_SID%\" for /d %%D in ("%BACKUP_ROOT%\rman\%ARG_SID%\*") do rd "%%D" >nul 2>&1
exit /b 0


REM ===========================================================================
REM 5. Catalog file retention. A file is kept while any row in it still
REM    points at backups that are on disk.
REM ===========================================================================
:purge_catalog_files
call "%LIB%" :log INFO "Step 5: catalog files older than %CATALOG_RETENTION_DAYS% days"
for /f "delims=" %%F in ('forfiles /p "%CATALOG_DIR%" /m "%ARG_SID%_catalog_*.csv" /d -%CATALOG_RETENTION_DAYS% /c "cmd /c echo @path" 2^>nul') do call :_pc_file %%F
exit /b 0
:_pc_file
findstr /c:",AVAILABLE," /c:",PARTIAL," "%~1" >nul 2>&1
if not errorlevel 1 (
    call "%LIB%" :log INFO "Keeping %~nx1, it still lists available backups"
    exit /b 0
)
call "%LIB%" :log INFO "Deleting catalog file %~nx1"
del /q "%~1"
exit /b 0
