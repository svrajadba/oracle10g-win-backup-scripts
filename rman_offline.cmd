@echo off
REM ===========================================================================
REM  rman_offline.cmd - RMAN cold (consistent) backup of one database
REM ---------------------------------------------------------------------------
REM  Usage:
REM     rman_offline.cmd <SID> [full|incr] [-root <backup_root>] [-par <parfile>]
REM     Type defaults to full (incremental level 0). incr = level 1.
REM
REM  Works for ARCHIVELOG and NOARCHIVELOG databases.
REM  Steps: shutdown immediate, startup mount, backup database (+ archive
REM  logs when in ARCHIVELOG mode) + controlfile + spfile, then put the
REM  database back in the state it was in before (open, mounted or down).
REM  The database is put back even when the backup fails.
REM
REM  Pieces go to  <BACKUP_ROOT>\rman\<SID>\<RUN_ID>\
REM  Exit code 0 = success. 6 = database could not be put back (urgent).
REM ===========================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
set "LIB=%~dp0common.cmd"
set "JOB_METHOD=RMAN_OFFLINE"
set "RC=0"
set "MSG="
set "WARN_MSG="
set "BACKUP_DIR="
set "LEVEL="
set "ORIG_STATUS="
set "NEED_RESTORE="

REM ---- 1. Arguments ---------------------------------------------------------
call "%LIB%" :parse_args %*
set "JOB_TYPE=%ARG_TYPE%"
if not defined JOB_TYPE set "JOB_TYPE=full"
if not defined ARG_SID (
    set "RC=2"
    set "MSG=Usage: rman_offline.cmd SID [full/incr] [-root dir] [-par file]"
    goto finish
)
if /i "%JOB_TYPE%"=="full" set "LEVEL=0"
if /i "%JOB_TYPE%"=="incr" set "LEVEL=1"
if not defined LEVEL (
    set "RC=2"
    set "MSG=Backup type must be full or incr"
    goto finish
)

REM ---- 2. Parfile, folders, log ---------------------------------------------
call "%LIB%" :init
if errorlevel 1 goto finish
call "%LIB%" :cat_start

REM ---- 3. Pre-checks --------------------------------------------------------
call "%LIB%" :resolve_sid
if errorlevel 1 goto finish
call "%LIB%" :db_query ORIG_STATUS "select status from v$instance"
if errorlevel 1 goto finish
call "%LIB%" :log INFO "Instance status before backup: %ORIG_STATUS%"

REM ---- 4. Shut down and mount -----------------------------------------------
set "NEED_RESTORE=1"
if /i not "%ORIG_STATUS%"=="DOWN" call "%LIB%" :db_exec "shutdown immediate"
call "%LIB%" :db_exec "startup mount"
call "%LIB%" :db_query DB_STATUS "select status from v$instance"
if errorlevel 1 goto restore
if /i not "%DB_STATUS%"=="MOUNTED" (
    set "RC=4"
    set "MSG=Could not mount database %ARG_SID%. Status: %DB_STATUS%"
    goto restore
)
call "%LIB%" :db_query LOG_MODE "select log_mode from v$database"
if errorlevel 1 goto restore
call "%LIB%" :log INFO "Database mounted. Log mode: %LOG_MODE%"

REM ---- 5. Backup folder and catalog row -------------------------------------
set "BACKUP_DIR=%BACKUP_ROOT%\rman\%ARG_SID%\%RUN_ID%"
call "%LIB%" :ensure_dir "%BACKUP_DIR%"
if errorlevel 1 goto restore

REM ---- 6. Build and run RMAN ------------------------------------------------
call :build_rman_script
call "%LIB%" :run_rman "%RCV%"
if not "%RMAN_RC%"=="0" (
    set "RC=5"
    set "MSG=RMAN backup failed with exit code %RMAN_RC%"
    goto restore
)
call "%LIB%" :log INFO "Backup completed"

REM ---- 7. Put the database back the way it was (always runs) ----------------
:restore
if not defined NEED_RESTORE goto finish
call :restore_db

:finish
call "%LIB%" :cat_finish
call "%LIB%" :cleanup
call "%LIB%" :summary
endlocal & exit /b %RC%


REM ===========================================================================
REM :restore_db
REM   OPEN before   -> alter database open (startup if it went down)
REM   MOUNTED before-> leave mounted
REM   DOWN/STARTED  -> shutdown immediate
REM ===========================================================================
:restore_db
REM Keep the backup result; status queries below must not overwrite it.
set "_saveRC=%RC%"
set "_saveMSG=%MSG%"
call "%LIB%" :log INFO "Returning database to its original state: %ORIG_STATUS%"
call "%LIB%" :db_query DB_STATUS "select status from v$instance"
if /i "%ORIG_STATUS%"=="OPEN" goto _rd_open
if /i "%ORIG_STATUS%"=="MOUNTED" goto _rd_check
call "%LIB%" :db_exec "shutdown immediate"
set "_want=DOWN"
goto _rd_verify

:_rd_open
if /i "%DB_STATUS%"=="DOWN" call "%LIB%" :db_exec "startup"
if /i "%DB_STATUS%"=="MOUNTED" call "%LIB%" :db_exec "alter database open;"
set "_want=OPEN"
goto _rd_verify

:_rd_check
if /i "%DB_STATUS%"=="DOWN" call "%LIB%" :db_exec "startup mount"
set "_want=MOUNTED"

:_rd_verify
call "%LIB%" :db_query DB_STATUS "select status from v$instance"
call "%LIB%" :log INFO "Database status now: %DB_STATUS%"
set "RC=%_saveRC%"
set "MSG=%_saveMSG%"
if /i "%DB_STATUS%"=="%_want%" exit /b 0
set "RC=6"
set "MSG=URGENT: database %ARG_SID% is %DB_STATUS% but should be %_want%. %_saveMSG%"
call "%LIB%" :log ERROR "%MSG%"
exit /b 1


REM ===========================================================================
REM :build_rman_script   writes the RMAN run block to %RCV%
REM   %% is how a single % is written in a batch file.
REM ===========================================================================
:build_rman_script
set "RCV=%TMP_BASE%_offline.rcv"
set "D=%BACKUP_DIR%"
> "%RCV%" echo run {
for /l %%i in (1,1,%RMAN_CHANNELS%) do >>"%RCV%" echo   allocate channel c%%i device type disk;
>>"%RCV%" echo   backup as compressed backupset incremental level %LEVEL% database format '%D%\df_%JOB_TYPE%_%%d_%%U';
if /i "%LOG_MODE%"=="ARCHIVELOG" >>"%RCV%" echo   crosscheck archivelog all;
if /i "%LOG_MODE%"=="ARCHIVELOG" >>"%RCV%" echo   backup as compressed backupset archivelog all not backed up 1 times format '%D%\arch_%%d_%%U' delete input;
if /i "%LOG_MODE%"=="ARCHIVELOG" >>"%RCV%" echo   delete noprompt archivelog all backed up 1 times to device type disk;
>>"%RCV%" echo   backup current controlfile format '%D%\cf_%JOB_TYPE%_%%d_%%U';
>>"%RCV%" echo   backup spfile format '%D%\spf_%JOB_TYPE%_%%d_%%U';
for /l %%i in (1,1,%RMAN_CHANNELS%) do >>"%RCV%" echo   release channel c%%i;
>>"%RCV%" echo }
>>"%RCV%" echo exit;
exit /b 0
