# Oracle backup scripts (Windows 2003 R2, Oracle 10.2)

Plain batch scripts for RMAN online, RMAN offline and Data Pump backups. A separate purge script handles cleanup, and a CSV catalog records every run. They are built to be called by Commvault as pre and post steps, and also run from Windows Task Scheduler.

## Files

| File | Purpose |
|---|---|
| `rman_online.cmd` | Hot backup. `<SID> <full\|incr\|arch>`. Fails if the DB is not OPEN or not in ARCHIVELOG mode. |
| `rman_offline.cmd` | Cold backup. `<SID> [full\|incr]` (default full). Works for ARCHIVELOG and NOARCHIVELOG databases. Always puts the DB back the way it was. |
| `expdp_full.cmd` | Full export as SYSTEM. `<SID>`. |
| `purge.cmd` | Housekeeping. `<SID>`. RMAN obsolete/expired, old expdp folders, catalog availability, old logs, old catalog files. |
| `common.cmd` | Shared functions (args, parfile, service lookup, SQL*Plus, RMAN, logging, catalog, summary). Not run directly. |
| `backup.par` | Settings (folders, retention, channels, Data Pump options). |
| `secrets.sample` | Template for the hidden `.secrets` file. |

Every script also accepts `-root <dir>` (overrides `BACKUP_ROOT`) and `-par <file>` (default `backup.par` in the script folder). Any other arguments, such as ones Commvault appends, are ignored and noted in the log.

## Folder layout

```
<BACKUP_ROOT>\rman\<SID>\<RUN_ID>\    cf_*, df_*, arch_*, spf_* pieces
<BACKUP_ROOT>\expdp\<SID>\<RUN_ID>\   expdp_full_<SID>_<ts>_NN.dmp + export log
<LOG_DIR>\<SID>\<RUN_ID>.log          detailed log of each run
<CATALOG_DIR>\<SID>_catalog_YYYYMM.csv
<script folder>\tmp\                  temp files, removed at the end of each run
```

`RUN_ID` = `<SID>_<METHOD>_<type>_<YYYYMMDDHHMMSS>`, for example `ORCL_RMAN_ONLINE_full_20261214220000`.

## How a SID is found

The SID argument is mandatory. The script checks that the Windows service `OracleService<SID>` exists and is RUNNING, reads its `ImagePath` from the registry to get ORACLE_HOME, and then sets `ORACLE_HOME`, `ORACLE_SID`, `PATH` and `NLS_DATE_FORMAT` itself. Nothing is hardcoded per server, so the same scripts work on the 10.2.0.5 and 10.2.0.2 machines.

## Output for Commvault

Detailed output (SQL*Plus, RMAN, expdp) goes only to the run's log file. The console gets a short result block:

```
[ORA-BACKUP] RESULT=FAILED RC=4 JOB=RMAN_ONLINE TYPE=full SID=ORCL
[ORA-BACKUP] RUN_ID=ORCL_RMAN_ONLINE_full_20261214220000
[ORA-BACKUP] ERROR=Database ORCL is not in ARCHIVELOG mode. Online backup not possible
[ORA-BACKUP] LOG=E:\orabackup_logs\ORCL\ORCL_RMAN_ONLINE_full_20261214220000.log
[ORA-BACKUP] ---- Oracle errors from the log ----
ORA-.... / RMAN-.... lines (only on failure)
```

| Exit code | Meaning |
|---|---|
| 0 | Success (RESULT=WARNING is still 0, for example expdp exit 5 or a short control_file_record_keep_time) |
| 2 | Bad arguments |
| 3 | Config problem (parfile, folders, secrets, WMIC) |
| 4 | Pre-check failed (service, DB state, archivelog mode, SQL*Plus) |
| 5 | Backup failed |
| 6 | **Urgent:** offline backup could not return the DB to its original state |
| 7 | One or more purge steps failed |

## Catalog CSV

One file per SID per month. Every field is always filled, with `-` when empty.

`RUN_ID, HOST, SID, METHOD, TYPE, START_TIME, END_TIME, STATUS, RC, LOCATION, FILE_COUNT, SIZE_MB, AVAILABILITY, AVAIL_CHECKED, LOG_FILE, MESSAGE`

* STATUS: `RUNNING`, `SUCCESS`, `WARNING` or `FAILED`. A row left at RUNNING means the script was killed.
* AVAILABILITY: `AVAILABLE` (all files on disk), `PARTIAL` (some removed, for example by delete obsolete), `PURGED` (none left) or `NONE` (the run produced no files). `purge.cmd` re-checks AVAILABLE and PARTIAL rows in every catalog file of the SID, so a December backup purged in February is updated in the December file.
* SIZE_MB is in 10^6 bytes, rounded down per file.
* Catalog files older than `CATALOG_RETENTION_DAYS` (by last-modified date) are deleted, but only when no row is still AVAILABLE or PARTIAL.

## RMAN commands

Every setting is in the `run {}` block, and no `CONFIGURE` settings are relied on. Online, in this order: allocate N channels, crosscheck archivelog, controlfile, 3 log switches, level 0/1 database (skipped for `arch`), 3 log switches, archive logs `not backed up 1 times ... delete input`, `delete noprompt archivelog all backed up 1 times to device type disk`, controlfile, spfile. All are compressed backupsets.

Offline: shutdown immediate, startup mount, level 0/1 database, archive logs (ARCHIVELOG databases only), controlfile, spfile. Then the DB goes back to OPEN, MOUNTED or DOWN, whichever it was before. This also happens when the backup fails.

Purge: `crosscheck backup`, `crosscheck archivelog all`, `delete noprompt obsolete recovery window of N days`, `delete noprompt expired backup`. Note that `delete obsolete` acts on every backup recorded in the controlfile, including any taken outside these scripts.

## Setup (per server)

1. Copy all files to a local folder without spaces or brackets, for example `D:\oracle_backup\scripts\`.
2. Edit `backup.par`: set `BACKUP_ROOT`, `LOG_DIR` and `CATALOG_DIR` (three separate folders) and the retentions.
3. Create the secrets file (needed only for expdp):
   ```
   cd /d D:\oracle_backup\scripts
   copy secrets.sample .secrets
   notepad .secrets
   attrib +h .secrets
   cacls .secrets /G Administrators:F SYSTEM:F <backup_account>:R
   cacls tmp /T /G Administrators:F SYSTEM:F <backup_account>:F
   ```
   (Run the `tmp` line after the first run creates the folder, or create it first with `mkdir tmp`.)
4. Run `wmic os get localdatetime` once as the account that will run the backups. On Windows 2003 the first WMIC call installs itself.
5. The account that runs the scripts (Commvault service account or the scheduled task account) must be a local administrator and in the `ORA_DBA` group, so that `/ as sysdba` works.
6. `forfiles.exe` must be present. It ships with Windows Server 2003 in `C:\Windows\system32`.
7. Check `control_file_record_keep_time`. Without a recovery catalog it should be at least `RMAN_RETENTION_DAYS` plus a few days. `purge.cmd` warns when it is shorter.

## Commvault

Configure this on the file system subclient that covers `BACKUP_ROOT` (and `CATALOG_DIR`, so the catalog goes to tape too):

* **Pre Backup Process:** `D:\oracle_backup\scripts\rman_online.cmd ORCL full`. You can use `expdp_full.cmd ORCL` or `rman_offline.cmd ORCL` instead.
* **Post Backup Process:** `D:\oracle_backup\scripts\purge.cmd ORCL`
* Leave "run post backup process even if the job fails" **off**, so nothing is purged when the file system backup failed.
* One schedule/subclient per database, as agreed.

## Windows Task Scheduler

Example:

```
schtasks /create /tn "ORCL RMAN full" /tr "D:\oracle_backup\scripts\rman_online.cmd ORCL full" /sc weekly /d SUN /st 22:00:00 /ru <domain\backup_account> /rp *
schtasks /create /tn "ORCL purge" /tr "D:\oracle_backup\scripts\purge.cmd ORCL" /sc daily /st 06:00:00 /ru <domain\backup_account> /rp *
```

The scripts take no input, find their own folder, set their own Oracle environment and return a proper exit code, which shows as "Last Result" in Task Scheduler.

## Test checklist

Run each test from a command prompt first, then once through Commvault.

| # | Test | Expected |
|---|---|---|
| 1 | `rman_online.cmd` with no arguments | RC=2, usage message |
| 2 | `rman_online.cmd NOSUCH full` | RC=4, service not found |
| 3 | `rman_online.cmd <10.2.0.2 SID> full` (NOARCHIVELOG) | RC=4, not in ARCHIVELOG mode |
| 4 | `rman_online.cmd <10.2.0.5 SID> full`, then `incr`, then `arch` | RC=0, pieces in run folder, CSV row SUCCESS/AVAILABLE, archive logs gone from disk |
| 5 | `rman_offline.cmd <10.2.0.2 SID>` | RC=0, DB back OPEN, no arch_* pieces |
| 6 | `rman_offline.cmd <10.2.0.5 SID> incr` | RC=0, DB back OPEN, arch_* pieces present |
| 7 | `expdp_full.cmd <SID>` | RC=0, dump + log in run folder, password not in any log or the tmp folder |
| 8 | Rename `.secrets` and run expdp | RC=3 |
| 9 | Set `BACKUP_ROOT` to a drive that doesn't exist | RC=3 |
| 10 | Set retentions to 0 and run `purge.cmd <SID>` | Old pieces and folders gone, CSV rows PURGED or PARTIAL |
| 11 | Online backup while the DB is mounted only | RC=4, not open |
| 12 | Check the Commvault job details for a failed run | Only the `[ORA-BACKUP]` block and the ORA-/RMAN- lines |

## Known limits (kept simple on purpose)

* Paths in `backup.par` must not contain spaces, brackets, `&` or `!`. The password must not contain `!` or `"`.
* No locking. Don't run two jobs for the same SID at the same time.
* expdp retention is by age only. If exports fail for longer than `EXPDP_RETENTION_DAYS`, purge still removes the older good ones. RMAN is protected by the recovery window.
* Log timestamps use the server's `%date% %time%` format. Catalog and file-name timestamps come from WMIC and are always `YYYY-MM-DD HH:MM:SS`.
