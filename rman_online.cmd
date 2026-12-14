@echo off
REM ===========================================================================
REM  rman_online.cmd - RMAN hot backup of one database (ARCHIVELOG mode only)
REM ---------------------------------------------------------------------------
REM  Usage:
REM     rman_online.cmd <SID> <full|incr|arch> [-root <backup_root>] [-par <parfile>]
REM
REM     full = incremental level 0 + archive logs + controlfile + spfile
REM     incr = incremental level 1 + archive logs + controlfile + spfile
REM     arch = archive logs + controlfile + spfile
REM
REM  Pieces go to  <BACKUP_ROOT>\rman\<SID>\<RUN_ID>\
REM  Archive logs are deleted from disk once they are backed up.
REM  Exit code 0 = success. Anything else = failure (see common.cmd).
REM ===========================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
set "LIB=%~dp0common.cmd"
set "JOB_METHOD=RMAN_ONLINE"
set "RC=0"
set "MSG="
set "WARN_MSG="
set "BACKUP_DIR="
set "LEVEL="

REM ---- 1. Arguments ---------------------------------------------------------
call "%LIB%" :parse_args %*
set "JOB_TYPE=%ARG_TYPE%"
if not defined ARG_SID (
    set "RC=2"
    set "MSG=Usage: rman_online.cmd SID full/incr/arch [-root dir] [-par file]"
    goto finish
)
if /i "%JOB_TYPE%"=="full" set "LEVEL=0"
if /i "%JOB_TYPE%"=="incr" set "LEVEL=1"
if /i "%JOB_TYPE%"=="arch" set "LEVEL=-"
if not defined LEVEL (
    set "RC=2"
    set "MSG=Backup type must be full, incr or arch"
    goto finish
)

REM ---- 2. Parfile, folders, log ---------------------------------------------
call "%LIB%" :init
if errorlevel 1 goto finish
call "%LIB%" :cat_start

REM ---- 3. Pre-checks: service, database open, archivelog mode ---------------
call "%LIB%" :resolve_sid
if errorlevel 1 goto finish
call "%LIB%" :db_query DB_STATUS "select status from v$instance"
if errorlevel 1 goto finish
call "%LIB%" :log INFO "Instance status: %DB_STATUS%"
if /i not "%DB_STATUS%"=="OPEN" (
    set "RC=4"
    set "MSG=Database %ARG_SID% is not open. Status: %DB_STATUS%"
    goto finish
)
call "%LIB%" :check_archivelog
if errorlevel 1 goto finish

REM ---- 4. Backup folder and catalog row -------------------------------------
set "BACKUP_DIR=%BACKUP_ROOT%\rman\%ARG_SID%\%RUN_ID%"
call "%LIB%" :ensure_dir "%BACKUP_DIR%"
if errorlevel 1 goto finish

REM ---- 5. Build the RMAN command file ---------------------------------------
call :build_rman_script

REM ---- 6. Run RMAN ----------------------------------------------------------
call "%LIB%" :run_rman "%RCV%"
if not "%RMAN_RC%"=="0" (
    set "RC=5"
    set "MSG=RMAN backup failed with exit code %RMAN_RC%"
    goto finish
)
call "%LIB%" :log INFO "Backup completed"

:finish
call "%LIB%" :cat_finish
call "%LIB%" :cleanup
call "%LIB%" :summary
endlocal & exit /b %RC%


REM ===========================================================================
REM :build_rman_script   writes the RMAN run block to %RCV%
REM   %% is how a single % is written in a batch file, so %%d_%%U reaches
REM   RMAN as %d_%U.
REM ===========================================================================
:build_rman_script
set "RCV=%TMP_BASE%_online.rcv"
set "D=%BACKUP_DIR%"
> "%RCV%" echo run {
for /l %%i in (1,1,%RMAN_CHANNELS%) do >>"%RCV%" echo   allocate channel c%%i device type disk;
>>"%RCV%" echo   crosscheck archivelog all;
>>"%RCV%" echo   backup current controlfile format '%D%\cf_%JOB_TYPE%_%%d_%%U';
>>"%RCV%" echo   sql 'alter system switch logfile';
>>"%RCV%" echo   sql 'alter system switch logfile';
>>"%RCV%" echo   sql 'alter system switch logfile';
if not "%LEVEL%"=="-" >>"%RCV%" echo   backup as compressed backupset incremental level %LEVEL% database format '%D%\df_%JOB_TYPE%_%%d_%%U';
if not "%LEVEL%"=="-" >>"%RCV%" echo   sql 'alter system switch logfile';
if not "%LEVEL%"=="-" >>"%RCV%" echo   sql 'alter system switch logfile';
if not "%LEVEL%"=="-" >>"%RCV%" echo   sql 'alter system switch logfile';
>>"%RCV%" echo   backup as compressed backupset archivelog all not backed up 1 times format '%D%\arch_%%d_%%U' delete input;
>>"%RCV%" echo   delete noprompt archivelog all backed up 1 times to device type disk;
>>"%RCV%" echo   backup current controlfile format '%D%\cf_%JOB_TYPE%_%%d_%%U';
>>"%RCV%" echo   backup spfile format '%D%\spf_%JOB_TYPE%_%%d_%%U';
for /l %%i in (1,1,%RMAN_CHANNELS%) do >>"%RCV%" echo   release channel c%%i;
>>"%RCV%" echo }
>>"%RCV%" echo exit;
exit /b 0
