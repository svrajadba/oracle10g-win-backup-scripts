@echo off
REM ===========================================================================
REM  expdp_full.cmd - Data Pump full export of one database as SYSTEM
REM ---------------------------------------------------------------------------
REM  Usage:
REM     expdp_full.cmd <SID> [-root <backup_root>] [-par <parfile>]
REM
REM  The SYSTEM password is read from the hidden secrets file (SECRETS_FILE,
REM  default <script folder>\.secrets, line SYSTEM_PWD=...). It is written to
REM  a temporary Data Pump parfile that is deleted as soon as expdp ends, so
REM  it never appears on a command line or in a log.
REM
REM  Dump files go to  <BACKUP_ROOT>\expdp\<SID>\<RUN_ID>\
REM  Directory object CV_EXPDP_DIR is pointed at that folder for each run.
REM  expdp exit 5 (completed with errors) = WARNING, or FAILED when
REM  EXPDP_WARN_AS_ERROR=Y in the parfile.
REM ===========================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
set "LIB=%~dp0common.cmd"
set "JOB_METHOD=EXPDP"
set "JOB_TYPE=full"
set "RC=0"
set "MSG="
set "WARN_MSG="
set "BACKUP_DIR="
set "DP_PAR="

REM ---- 1. Arguments ---------------------------------------------------------
call "%LIB%" :parse_args %*
if not defined ARG_SID (
    set "RC=2"
    set "MSG=Usage: expdp_full.cmd SID [-root dir] [-par file]"
    goto finish
)

REM ---- 2. Parfile, folders, log ---------------------------------------------
call "%LIB%" :init
if errorlevel 1 goto finish
call "%LIB%" :cat_start

REM ---- 3. Pre-checks: service, database open, secrets -----------------------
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
if not exist "%SECRETS_FILE%" (
    set "RC=3"
    set "MSG=Secrets file not found: %SECRETS_FILE%"
    goto finish
)

REM ---- 4. Backup folder, directory object, catalog row ----------------------
set "BACKUP_DIR=%BACKUP_ROOT%\expdp\%ARG_SID%\%RUN_ID%"
call "%LIB%" :ensure_dir "%BACKUP_DIR%"
if errorlevel 1 goto finish
call "%LIB%" :db_exec "create or replace directory CV_EXPDP_DIR as '%BACKUP_DIR%';" "grant read, write on directory CV_EXPDP_DIR to system;"
if errorlevel 1 (
    set "RC=5"
    set "MSG=Could not create directory object CV_EXPDP_DIR"
    goto finish
)

REM ---- 5. Data Pump parfile (holds the password, deleted right after) -------
set "DP_PAR=%TMP_BASE%_expdp.par"
call :write_dp_parfile
if errorlevel 1 goto finish

REM ---- 6. Run expdp ---------------------------------------------------------
call "%LIB%" :log INFO "Starting expdp full=y"
"%ORACLE_HOME%\bin\expdp.exe" parfile="%DP_PAR%" > "%TMP_BASE%_expdp.out" 2>&1
set "DP_RC=%errorlevel%"
del /q "%DP_PAR%" >nul 2>&1
>>"%LOGFILE%" echo ----------------------------- expdp output ----------------------------
type "%TMP_BASE%_expdp.out" >> "%LOGFILE%"
>>"%LOGFILE%" echo -----------------------------------------------------------------------
call "%LIB%" :log INFO "expdp finished with exit code %DP_RC%"

if "%DP_RC%"=="0" goto finish
if not "%DP_RC%"=="5" (
    set "RC=5"
    set "MSG=expdp failed with exit code %DP_RC%"
    goto finish
)
if /i "%EXPDP_WARN_AS_ERROR%"=="Y" (
    set "RC=5"
    set "MSG=expdp completed with errors (exit 5)"
    goto finish
)
set "WARN_MSG=expdp completed with errors (exit 5). Check the log"

:finish
if defined DP_PAR del /q "%DP_PAR%" >nul 2>&1
call "%LIB%" :cat_finish
call "%LIB%" :cleanup
call "%LIB%" :summary
endlocal & exit /b %RC%


REM ===========================================================================
REM :write_dp_parfile
REM   Reads SYSTEM_PWD from the secrets file inside its own SETLOCAL so the
REM   password never reaches the rest of the script. Password must not
REM   contain  !  or  "
REM ===========================================================================
:write_dp_parfile
setlocal EnableDelayedExpansion
set "SYSTEM_PWD="
for /f "usebackq eol=# tokens=1,* delims==" %%k in ("%SECRETS_FILE%") do if /i "%%k"=="SYSTEM_PWD" set "SYSTEM_PWD=%%l"
if not defined SYSTEM_PWD (
    endlocal
    set "RC=3"
    set "MSG=SYSTEM_PWD not found in secrets file"
    exit /b 1
)
> "%DP_PAR%" echo userid=system/"!SYSTEM_PWD!"
>>"%DP_PAR%" echo full=y
>>"%DP_PAR%" echo directory=CV_EXPDP_DIR
>>"%DP_PAR%" echo dumpfile=expdp_full_%ARG_SID%_%RUN_TS%_%%U.dmp
>>"%DP_PAR%" echo filesize=%EXPDP_FILESIZE%
>>"%DP_PAR%" echo logfile=expdp_full_%ARG_SID%_%RUN_TS%.log
if /i "%EXPDP_CONSISTENT%"=="Y" >>"%DP_PAR%" echo flashback_time="to_timestamp(to_char(sysdate,'YYYY-MM-DD HH24:MI:SS'),'YYYY-MM-DD HH24:MI:SS')"
endlocal
exit /b 0
