@echo off
REM ===========================================================================
REM  common.cmd - shared functions for the Oracle backup scripts
REM ---------------------------------------------------------------------------
REM  Not meant to be run on its own. The job scripts call a function like this:
REM      call "%SCRIPT_DIR%common.cmd" :function_name arg1 arg2 ...
REM  The line below jumps to the requested label inside this file.
REM
REM  Conventions
REM   * No SETLOCAL in here: functions return values through variables in the
REM     caller's environment (the caller has its own SETLOCAL).
REM   * A function that fails sets RC (exit code) and MSG (short reason) and
REM     returns errorlevel 1. The caller then does "goto finish".
REM   * Detailed output goes to %LOGFILE% only. Commvault/Task Scheduler see
REM     just the short summary printed by :summary.
REM
REM  Exit codes used by all scripts
REM     0 = success (or success with warnings, see summary)
REM     2 = bad command-line arguments
REM     3 = configuration problem (parfile, folders, secrets)
REM     4 = pre-check failed (service, database state, archivelog mode)
REM     5 = backup failed
REM     6 = database could not be returned to its original state (offline)
REM     7 = purge failed
REM ===========================================================================
call %*
exit /b %errorlevel%


REM ---------------------------------------------------------------------------
REM :parse_args <all script args>
REM   Arg 1 = SID (mandatory), arg 2 = backup type when it does not start
REM   with "-". Options: -root <dir>  -par <file>
REM   Anything else (for example arguments Commvault appends) is ignored.
REM   Sets ARG_SID, ARG_TYPE, ARG_ROOT, ARG_PAR, ARG_IGNORED
REM ---------------------------------------------------------------------------
:parse_args
set "ARG_SID="
set "ARG_TYPE="
set "ARG_ROOT="
set "ARG_PAR="
set "ARG_IGNORED="
if "%~1"=="" exit /b 0
set "_a=%~1"
if "%_a:~0,1%"=="-" goto _pa_loop
set "ARG_SID=%~1"
shift
if "%~1"=="" exit /b 0
set "_a=%~1"
if "%_a:~0,1%"=="-" goto _pa_loop
set "ARG_TYPE=%~1"
shift
:_pa_loop
if "%~1"=="" exit /b 0
if /i "%~1"=="-root" (
    set "ARG_ROOT=%~2"
    shift
    shift
    goto _pa_loop
)
if /i "%~1"=="-par" (
    set "ARG_PAR=%~2"
    shift
    shift
    goto _pa_loop
)
set "ARG_IGNORED=%ARG_IGNORED% %~1"
shift
goto _pa_loop


REM ---------------------------------------------------------------------------
REM :now
REM   Sets NOW_TS = YYYYMMDDHHMMSS and NOW_DT = YYYY-MM-DD HH:MM:SS.
REM   Uses WMIC so the result does not depend on regional settings.
REM ---------------------------------------------------------------------------
:now
set "_ldt="
for /f "tokens=2 delims==" %%t in ('wmic os get localdatetime /value 2^>nul ^| find "="') do set "_ldt=%%t"
if not defined _ldt (
    set "RC=3"
    set "MSG=Could not read the date and time with WMIC"
    exit /b 1
)
set "NOW_TS=%_ldt:~0,14%"
set "NOW_DT=%_ldt:~0,4%-%_ldt:~4,2%-%_ldt:~6,2% %_ldt:~8,2%:%_ldt:~10,2%:%_ldt:~12,2%"
exit /b 0


REM ---------------------------------------------------------------------------
REM :init
REM   Needs: SCRIPT_DIR, ARG_SID, ARG_PAR, ARG_ROOT, JOB_METHOD, JOB_TYPE
REM   Reads the parfile, prepares folders and sets RUN_ID, LOGFILE, CAT_FILE,
REM   TMP_BASE, START_DT.
REM ---------------------------------------------------------------------------
:init
call :now
if errorlevel 1 exit /b 1
set "RUN_TS=%NOW_TS%"
set "START_DT=%NOW_DT%"
set "RUN_ID=%ARG_SID%_%JOB_METHOD%_%JOB_TYPE%_%RUN_TS%"

REM Defaults. Anything in the parfile overrides these.
set "BACKUP_ROOT="
set "LOG_DIR="
set "CATALOG_DIR="
set "RMAN_CHANNELS=2"
set "RMAN_RETENTION_DAYS=7"
set "EXPDP_RETENTION_DAYS=7"
set "LOG_RETENTION_DAYS=30"
set "CATALOG_RETENTION_DAYS=60"
set "EXPDP_FILESIZE=4G"
set "EXPDP_CONSISTENT=Y"
set "EXPDP_WARN_AS_ERROR=N"
set "SECRETS_FILE=%SCRIPT_DIR%.secrets"

if not defined ARG_PAR set "ARG_PAR=%SCRIPT_DIR%backup.par"
if not exist "%ARG_PAR%" (
    set "RC=3"
    set "MSG=Parameter file not found: %ARG_PAR%"
    exit /b 1
)
for /f "usebackq eol=# tokens=1,* delims==" %%k in ("%ARG_PAR%") do set "%%k=%%l"

REM Command-line -root wins over BACKUP_ROOT from the parfile.
if defined ARG_ROOT set "BACKUP_ROOT=%ARG_ROOT%"

if not defined BACKUP_ROOT (
    set "RC=3"
    set "MSG=BACKUP_ROOT is not set. Give -root or set it in the parfile"
    exit /b 1
)
if not defined LOG_DIR (
    set "RC=3"
    set "MSG=LOG_DIR is not set in the parfile"
    exit /b 1
)
if not defined CATALOG_DIR (
    set "RC=3"
    set "MSG=CATALOG_DIR is not set in the parfile"
    exit /b 1
)

REM Commas would break the CSV catalog, so they are not allowed in these.
set "_bad="
if not "%ARG_SID:,=%"=="%ARG_SID%" set "_bad=SID"
if not "%BACKUP_ROOT:,=%"=="%BACKUP_ROOT%" set "_bad=BACKUP_ROOT"
if not "%LOG_DIR:,=%"=="%LOG_DIR%" set "_bad=LOG_DIR"
if not "%CATALOG_DIR:,=%"=="%CATALOG_DIR%" set "_bad=CATALOG_DIR"
if defined _bad (
    set "RC=3"
    set "MSG=%_bad% must not contain a comma"
    exit /b 1
)

call :ensure_dir "%LOG_DIR%\%ARG_SID%"
if errorlevel 1 exit /b 1
call :ensure_dir "%CATALOG_DIR%"
if errorlevel 1 exit /b 1
call :ensure_dir "%SCRIPT_DIR%tmp"
if errorlevel 1 exit /b 1

set "LOGFILE=%LOG_DIR%\%ARG_SID%\%RUN_ID%.log"
set "CAT_FILE=%CATALOG_DIR%\%ARG_SID%_catalog_%RUN_TS:~0,6%.csv"
set "TMP_BASE=%SCRIPT_DIR%tmp\%RUN_ID%"
set "CAT_HEADER=RUN_ID,HOST,SID,METHOD,TYPE,START_TIME,END_TIME,STATUS,RC,LOCATION,FILE_COUNT,SIZE_MB,AVAILABILITY,AVAIL_CHECKED,LOG_FILE,MESSAGE"

> "%LOGFILE%" echo ==========================================================
>>"%LOGFILE%" echo  Run id    : %RUN_ID%
>>"%LOGFILE%" echo  Host      : %COMPUTERNAME%
>>"%LOGFILE%" echo  Job       : %JOB_METHOD% %JOB_TYPE%
>>"%LOGFILE%" echo  Started   : %START_DT%
>>"%LOGFILE%" echo  Parfile   : %ARG_PAR%
>>"%LOGFILE%" echo  Root      : %BACKUP_ROOT%
>>"%LOGFILE%" echo ==========================================================
if defined ARG_IGNORED call :log INFO "Ignored extra arguments:%ARG_IGNORED%"
exit /b 0


REM ---------------------------------------------------------------------------
REM :ensure_dir <folder>   creates the folder if it is missing
REM ---------------------------------------------------------------------------
:ensure_dir
if not exist "%~1\" mkdir "%~1" >nul 2>&1
if not exist "%~1\" (
    set "RC=3"
    set "MSG=Cannot create folder %~1"
    exit /b 1
)
exit /b 0


REM ---------------------------------------------------------------------------
REM :log <LEVEL> "<message>"   writes one line to the detailed log
REM   Keep messages free of the characters  < > | &
REM ---------------------------------------------------------------------------
:log
if not defined LOGFILE goto _log_console
>>"%LOGFILE%" echo [%date% %time%] [%~1] %~2
exit /b 0
:_log_console
echo [%~1] %~2
exit /b 0


REM ---------------------------------------------------------------------------
REM :resolve_sid
REM   Checks that Windows service OracleService<SID> exists and is running,
REM   reads ORACLE_HOME from the service's ImagePath and sets the environment.
REM ---------------------------------------------------------------------------
:resolve_sid
set "_svc=OracleService%ARG_SID%"
sc query "%_svc%" >nul 2>&1
if errorlevel 1 (
    set "RC=4"
    set "MSG=Windows service %_svc% not found. Check the SID"
    exit /b 1
)
set "_state="
for /f "tokens=4" %%s in ('sc query "%_svc%" ^| findstr /c:"STATE"') do set "_state=%%s"
if /i not "%_state%"=="RUNNING" (
    set "RC=4"
    set "MSG=Windows service %_svc% is not running. State: %_state%"
    exit /b 1
)
set "_img="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SYSTEM\CurrentControlSet\Services\%_svc%" /v ImagePath 2^>nul ^| findstr /i "ImagePath"') do set "_img=%%b"
if not defined _img (
    set "RC=4"
    set "MSG=Cannot read ImagePath of service %_svc%"
    exit /b 1
)
set _img=%_img:"=%
set "_img=%_img:\bin\ORACLE.EXE=|%"
set "ORACLE_HOME="
for /f "tokens=1 delims=|" %%h in ("%_img%") do set "ORACLE_HOME=%%h"
if not exist "%ORACLE_HOME%\bin\sqlplus.exe" (
    set "RC=4"
    set "MSG=ORACLE_HOME derived from service is not valid: %ORACLE_HOME%"
    exit /b 1
)
set "ORACLE_SID=%ARG_SID%"
set "PATH=%ORACLE_HOME%\bin;%PATH%"
set "NLS_DATE_FORMAT=YYYY-MM-DD HH24:MI:SS"
call :log INFO "Service %_svc% is running. ORACLE_HOME=%ORACLE_HOME%"
exit /b 0


REM ---------------------------------------------------------------------------
REM :db_query <VAR> "<single select statement without semicolon>"
REM   Runs the query as / as sysdba and puts the first output line in VAR.
REM   VAR becomes DOWN when the instance is not started.
REM ---------------------------------------------------------------------------
:db_query
set "%~1="
set "_sqlf=%TMP_BASE%_q.sql"
set "_outf=%TMP_BASE%_q.out"
> "%_sqlf%" echo set heading off feedback off pagesize 0 verify off echo off trimout on
>>"%_sqlf%" echo %~2;
>>"%_sqlf%" echo exit
"%ORACLE_HOME%\bin\sqlplus.exe" -s -L "/ as sysdba" @"%_sqlf%" > "%_outf%" 2>&1
findstr /c:"ORA-01034" /c:"ORA-27101" "%_outf%" >nul 2>&1
if not errorlevel 1 (
    set "%~1=DOWN"
    del /q "%_sqlf%" "%_outf%" >nul 2>&1
    exit /b 0
)
findstr /r /c:"ORA-[0-9]" /c:"SP2-[0-9]" "%_outf%" >nul 2>&1
if not errorlevel 1 (
    call :log ERROR "Query failed: %~2"
    type "%_outf%" >> "%LOGFILE%"
    del /q "%_sqlf%" "%_outf%" >nul 2>&1
    set "RC=4"
    set "MSG=SQL*Plus query failed. See log"
    exit /b 1
)
for /f "usebackq tokens=* delims=" %%L in ("%_outf%") do if not defined %~1 set "%~1=%%L"
del /q "%_sqlf%" "%_outf%" >nul 2>&1
exit /b 0


REM ---------------------------------------------------------------------------
REM :db_exec "<statement 1>" "<statement 2>" ...
REM   Runs SQL*Plus statements as / as sysdba, output goes to the log.
REM   Returns SQL*Plus exit code. Callers re-check the database state after.
REM ---------------------------------------------------------------------------
:db_exec
set "_sqlf=%TMP_BASE%_x.sql"
> "%_sqlf%" echo whenever sqlerror exit failure
:_dx_loop
if "%~1"=="" goto _dx_run
>>"%_sqlf%" echo %~1
call :log INFO "SQL: %~1"
shift
goto _dx_loop
:_dx_run
>>"%_sqlf%" echo exit
"%ORACLE_HOME%\bin\sqlplus.exe" -s -L "/ as sysdba" @"%_sqlf%" >> "%LOGFILE%" 2>&1
set "_sqlrc=%errorlevel%"
del /q "%_sqlf%" >nul 2>&1
exit /b %_sqlrc%


REM ---------------------------------------------------------------------------
REM :check_archivelog   fails with RC=4 when the database is NOARCHIVELOG
REM ---------------------------------------------------------------------------
:check_archivelog
call :db_query LOG_MODE "select log_mode from v$database"
if errorlevel 1 exit /b 1
call :log INFO "Log mode: %LOG_MODE%"
if /i not "%LOG_MODE%"=="ARCHIVELOG" (
    set "RC=4"
    set "MSG=Database %ARG_SID% is not in ARCHIVELOG mode. Online backup not possible"
    exit /b 1
)
exit /b 0


REM ---------------------------------------------------------------------------
REM :run_rman "<command file>"
REM   Runs RMAN with the command file, appends its log to the main log.
REM   Sets RMAN_RC.
REM ---------------------------------------------------------------------------
:run_rman
set "_rlog=%TMP_BASE%_rman.log"
call :log INFO "Starting RMAN. Command file follows"
type "%~1" >> "%LOGFILE%"
"%ORACLE_HOME%\bin\rman.exe" target / cmdfile="%~1" log="%_rlog%" >nul 2>&1
set "RMAN_RC=%errorlevel%"
>>"%LOGFILE%" echo ----------------------------- RMAN output -----------------------------
if exist "%_rlog%" type "%_rlog%" >> "%LOGFILE%"
>>"%LOGFILE%" echo -----------------------------------------------------------------------
del /q "%_rlog%" >nul 2>&1
call :log INFO "RMAN finished with exit code %RMAN_RC%"
exit /b %RMAN_RC%


REM ---------------------------------------------------------------------------
REM :dir_summary "<folder>"
REM   Sets SUM_FILES (number of files) and SUM_MB (total size, MB of 10^6
REM   bytes, rounded down; avoids the 2 GB limit of SET /A).
REM ---------------------------------------------------------------------------
:dir_summary
set "SUM_FILES=0"
set "SUM_MB=0"
if "%~1"=="" exit /b 0
if not exist "%~1\" exit /b 0
for %%F in ("%~1\*") do call :_ds_add "%%~zF"
exit /b 0
:_ds_add
set /a SUM_FILES+=1
set "_s=%~1"
if "%_s:~6%"=="" exit /b 0
set /a SUM_MB+=%_s:~0,-6%
exit /b 0


REM ---------------------------------------------------------------------------
REM Catalog (CSV) functions
REM   One file per SID per month: <CATALOG_DIR>\<SID>_catalog_YYYYMM.csv
REM   Every field is always filled (a dash when empty) so the file can be
REM   read back with FOR /F.
REM ---------------------------------------------------------------------------
:cat_start
set "CAT_END=-"
set "CAT_STATUS=RUNNING"
set "CAT_LOC=%BACKUP_DIR%"
if not defined CAT_LOC set "CAT_LOC=-"
set "CAT_FILES=0"
set "CAT_MB=0"
set "CAT_AVAIL=-"
set "CAT_CHECKED=-"
set "CAT_MSG=-"
call :cat_write
set "CAT_STARTED=1"
exit /b 0

:cat_finish
REM Needs RC, MSG and optionally WARN_MSG. Fills in end time, status, files.
if not defined CAT_STARTED exit /b 0
call :now
set "CAT_END=%NOW_DT%"
set "CAT_STATUS=SUCCESS"
if defined WARN_MSG set "CAT_STATUS=WARNING"
if not "%RC%"=="0" set "CAT_STATUS=FAILED"
if defined BACKUP_DIR set "CAT_LOC=%BACKUP_DIR%"
call :dir_summary "%BACKUP_DIR%"
set "CAT_FILES=%SUM_FILES%"
set "CAT_MB=%SUM_MB%"
set "CAT_AVAIL=AVAILABLE"
if "%SUM_FILES%"=="0" set "CAT_AVAIL=NONE"
set "CAT_CHECKED=%NOW_DT%"
set "CAT_MSG=-"
if defined WARN_MSG set "CAT_MSG=%WARN_MSG%"
if defined MSG set "CAT_MSG=%MSG%"
set "CAT_MSG=%CAT_MSG:,=;%"
call :cat_write
exit /b 0

:cat_write
REM Free-text fields: commas become semicolons so columns never shift.
REM Path fields cannot contain commas (checked in :init).
if not defined CAT_MSG set "CAT_MSG=-"
set "CAT_MSG=%CAT_MSG:,=;%"
set "_host=%COMPUTERNAME:,=;%"
if not exist "%CAT_FILE%" > "%CAT_FILE%" echo %CAT_HEADER%
findstr /v /b /c:"%RUN_ID%," "%CAT_FILE%" > "%CAT_FILE%.tmp"
>>"%CAT_FILE%.tmp" echo %RUN_ID%,%_host%,%ARG_SID%,%JOB_METHOD%,%JOB_TYPE%,%START_DT%,%CAT_END%,%CAT_STATUS%,%RC%,%CAT_LOC%,%CAT_FILES%,%CAT_MB%,%CAT_AVAIL%,%CAT_CHECKED%,%LOGFILE%,%CAT_MSG%
move /y "%CAT_FILE%.tmp" "%CAT_FILE%" >nul
exit /b 0


REM ---------------------------------------------------------------------------
REM :summary   prints the short result that Commvault / Task Scheduler sees
REM ---------------------------------------------------------------------------
:summary
set "_res=SUCCESS"
if defined WARN_MSG set "_res=WARNING"
if not "%RC%"=="0" set "_res=FAILED"
echo [ORA-BACKUP] RESULT=%_res% RC=%RC% JOB=%JOB_METHOD% TYPE=%JOB_TYPE% SID=%ARG_SID%
if defined RUN_ID echo [ORA-BACKUP] RUN_ID=%RUN_ID%
if defined BACKUP_DIR echo [ORA-BACKUP] LOCATION=%BACKUP_DIR% FILES=%CAT_FILES% SIZE_MB=%CAT_MB%
if defined WARN_MSG echo [ORA-BACKUP] WARNING=%WARN_MSG%
if defined MSG echo [ORA-BACKUP] ERROR=%MSG%
if defined LOGFILE echo [ORA-BACKUP] LOG=%LOGFILE%
if "%RC%"=="0" goto _sum_end
if not defined LOGFILE goto _sum_end
if not exist "%LOGFILE%" goto _sum_end
echo [ORA-BACKUP] ---- Oracle errors from the log ----
findstr /r /c:"^ORA-[0-9]" /c:"^RMAN-[0-9]" /c:"^UDE-[0-9]" /c:"^SP2-[0-9]" "%LOGFILE%"
:_sum_end
if defined LOGFILE if exist "%LOGFILE%" (
    >>"%LOGFILE%" echo ==========================================================
    >>"%LOGFILE%" echo  Result    : %_res%  RC=%RC%
    >>"%LOGFILE%" echo ==========================================================
)
exit /b 0


REM ---------------------------------------------------------------------------
REM :cleanup   removes this run's temporary files (never leaves secrets behind)
REM ---------------------------------------------------------------------------
:cleanup
if defined TMP_BASE del /q "%TMP_BASE%_*" >nul 2>&1
exit /b 0
