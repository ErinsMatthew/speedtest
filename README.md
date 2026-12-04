# speedtest

Shell utilities for running, processing, and archiving Internet speed tests
from Ookla and Cloudflare.

## Workflow

1. `speedtest.sh` runs a test and writes normalized JSON plus the raw provider
   response.
2. `process-results.sh` imports normalized JSON files into a SQLite database.
3. `archive-results.sh` moves old processed and raw JSON files into monthly,
   gzip-compressed tar archives.
4. `update-ookla-servers.sh` refreshes the active Ookla server catalog used by
   the database.

The runner scripts combine steps 1 and 2:

- `run-and-process-speedtest.sh` runs Ookla, excluding servers marked `Y` in the
  `servers` table.
- `run-and-process-cloudflare-speedtest.sh` runs Cloudflare.

```mermaid
flowchart LR
    wrapper["Run-and-process wrapper"] --> test["speedtest.sh"]
    manual["Manual invocation"] --> test
    test --> provider["Ookla or Cloudflare"]
    provider -->|raw response| raw["raw/*.json"]
    raw --> filter["Provider jq filter"]
    test -->|failed test| failure["failure.jq"]
    filter --> normalized["results/*.json"]
    failure --> normalized
    normalized --> processor["process-results.sh"]
    processor --> database[("speedtest.db")]
    processor --> processed["processed/*.json"]
    raw --> archive["archive-results.sh"]
    processed --> archive
    archive --> bundles["Monthly .tar.gz archives"]
    server_list["Ookla JSON server list"] --> updater["update-ookla-servers.sh"]
    updater --> database
```

`update-ookla-servers.sh` refreshes the Ookla catalog independently of test
runs. Initialize it before the first automated Ookla test so a selectable
server is available:

```sh
./update-ookla-servers.sh
```

## Usage

Run a single test and write its output to the current directory:

```sh
./speedtest.sh -o -r .
./speedtest.sh -c -r .
```

Process normalized result JSON files from a directory:

```sh
./process-results.sh -r .
```

Use an existing or custom SQLite database:

```sh
./process-results.sh -r /path/to/results -b /path/to/speedtest.db
```

Archive processed and raw result files:

```sh
./archive-results.sh -r .
```

Refresh the Ookla server table using the live server list:

```sh
./update-ookla-servers.sh -b /path/to/speedtest.db

# Or provide captured output instead
speedtest --servers --format=json | ./update-ookla-servers.sh -b /path/to/speedtest.db
./update-ookla-servers.sh -f servers.json -b /path/to/speedtest.db
```

Print options and examples for a script:

```sh
./speedtest.sh -h
./process-results.sh -h
./archive-results.sh -h
./deploy.sh -h
```

### Deployment

From the repository root, deploy shell scripts and jq filters to the Pi:

```sh
./deploy.sh
```

By default, deployment uses `~/.ssh/id_speedtest` and connects to
`speedtest@pihole`. Override either setting with `-i key` or `-t user@host`;
the `SPEEDTEST_SSH_KEY` and `SPEEDTEST_TARGET` environment variables can also
set defaults. The script creates `~/bin` and `~/filters` remotely with mode
`0755`, then rsyncs the operational shell scripts (not `deploy.sh`) and
`filters/*.jq` without deleting other files.

Use `-s` if remote directory ownership needs to be corrected with sudo, `-r`
to refresh the Ookla server catalog, and `-u` to install and enable the
systemd timers:

```sh
./deploy.sh -i ~/.ssh/id_speedtest -t speedtest@pihole -r -u
```

The deployment flow prepares the remote directories before copying files:

```mermaid
flowchart LR
    deploy["deploy.sh"] --> ssh["SSH: install ~/bin and ~/filters"]
    ssh --> rsync["Rsync shell scripts and jq filters"]
    rsync --> refresh{"-r specified?"}
    refresh -->|yes| update["Run update-ookla-servers.sh remotely"]
    refresh -->|no| done["Deployment complete"]
    update --> done
```

### Systemd timers

`Systemd/ookla-speedtest.timer` runs the Ookla runner at 12 minutes past every
hour in the system's local time. Its paired oneshot service runs from the
user's home directory so `./filters` resolves to `~/filters`.
`Systemd/update-ookla-servers.timer` runs `update-ookla-servers.sh` once a day
at midnight in the system's local time.

By default, `deploy.sh` does not install the systemd units. Pass `-u` to copy
them to `~/.config/systemd/user/`, reload the user systemd manager, and enable
and start both timers:

```sh
./deploy.sh -u
```

To keep the timers running while the `speedtest` user is logged out, enable
lingering once with an account that can use sudo:

```sh
sudo loginctl enable-linger speedtest
```

Check the schedule and service log with:

```sh
systemctl --user list-timers ookla-speedtest.timer
systemctl --user list-timers update-ookla-servers.timer
journalctl --user -u ookla-speedtest.service
journalctl --user -u update-ookla-servers.service
```

### `speedtest.sh`

```text
Usage: speedtest.sh [-dh] [-f dir] [-r dir] -c | -o

-c        run the Cloudflare speed test
-d        output debug information
-f dir    use dir as the jq filter directory
-h        show help
-o        run the Ookla speed test
-r dir    use dir as the output directory
```
Exactly one of `-c` or `-o` is required. For Ookla, automatic server selection
excludes rows whose `servers.excluded` value is `Y`. JQ filters default to the
`./filters/` directory under the current working directory; use `-f` to override
that path.
When `-r` is supplied, it changes the output directory only; the Ookla server
catalog database remains `$HOME/results/speedtest.db`.

### `process-results.sh`

```text
Usage: process-results.sh [-dh] [-b file] [-r dir]

-b file   use file as the SQLite output database
-d        output debug information
-h        show help
-r dir    use dir as the results directory
```

The database defaults to `speedtest.db` in the results directory. A path
provided with `-b` is used as given; SQLite creates the database if it does not
exist (its parent directory must already exist).

### `archive-results.sh`

```text
Usage: archive-results.sh [-dh] [-r dir]

-d        output debug information
-h        show help
-r dir    use dir as the results directory
```

### `update-ookla-servers.sh`

```text
Usage: update-ookla-servers.sh [-dh] [-b file] [-f file]

-b file   use file as the SQLite database
-d        output debug information
-f file   read speedtest --servers --format=json output from file
-h        show help
```

The input must be the JSON server list from
`speedtest --servers --format=json`. When neither `-f` nor piped input is
provided, the script runs that command itself. It defaults to
`$HOME/results/speedtest.db`, the same database used by `speedtest.sh` when
`-r` is omitted. Existing
`excluded` and `notes` values are preserved during catalog updates. Servers
missing from a successful refresh are marked inactive and are not selected for
automated Ookla tests.

## Directory layout

Given a results directory, the scripts use these paths:

```text
<results>/
  results/
    results-YYYYMMDD-HHMMSS-PID.json
  speedtest.db
  errors/
    speedtest.txt
    process.txt
    archive.txt
  raw/
    results-YYYYMMDD-HHMMSS-PID.json
  processed/
    results-YYYYMMDD-HHMMSS-PID.json
```

- Normalized result JSON is written under `results/`. For compatibility,
  `process-results.sh` also imports legacy JSON files in the results-directory
  root.
- Raw provider JSON is written under `raw/`.
- Successfully imported JSON files are moved to `processed/`.
- Empty files are removed and logged rather than imported.
- Files in `processed/` and `raw/` are archived by year and month as
  `YYYY-MM.tar.gz`.

The scripts create required output subdirectories on each run; no separate
one-time setup is needed for the default `$HOME/results` directory. A custom
results directory passed with `-r` must already exist. Keep `common.sh` beside
the shell scripts; it provides shared debugging, dependency checks, directory
creation, and SQLite helpers.

## SQLite database

The database contains `sources`, `servers`, `results`, and `missing_period`
tables. `results.source_id` references `sources.source_id`, and
`results.server_id` references `servers.server_id`.

```mermaid
erDiagram
    SOURCES ||--o{ SERVERS : provides
    SOURCES o|--o{ RESULTS : identifies
    SERVERS o|--o{ RESULTS : serves

    SOURCES {
        INTEGER source_id PK
        TEXT source_name UK
    }
    SERVERS {
        TEXT server_id PK
        INTEGER source_id FK
        TEXT server_name
        TEXT server_location
        TEXT server_country
        TEXT excluded
        TEXT notes
        INTEGER active
    }
    RESULTS {
        TEXT timestamp
        FLOAT ping
        FLOAT download
        FLOAT upload
        INTEGER source_id FK
        TEXT run_id
        TEXT server_id FK
    }
    MISSING_PERIOD {
        TEXT timestamp PK
    }
```

Script-managed SQLite writes enable foreign-key enforcement. Existing database
rows are not retroactively checked when enforcement is enabled; inspect them
with `PRAGMA foreign_key_check;` if the database predates this behavior.

### `sources`

```sql
CREATE TABLE sources (
    source_id INTEGER PRIMARY KEY,
    source_name TEXT NOT NULL UNIQUE
);
```

| Column | SQLite type | Meaning |
| --- | --- | --- |
| `source_id` | `INTEGER` | Stable numeric primary key for a test source. |
| `source_name` | `TEXT` | Provider name, such as `Ookla`, `Cloudflare`, or `Script`. |

### `servers`

```sql
CREATE TABLE servers (
    server_id TEXT PRIMARY KEY,
    source_id INTEGER NOT NULL,
    server_name TEXT NOT NULL,
    server_location TEXT NOT NULL,
    server_country TEXT,
    excluded TEXT NOT NULL DEFAULT 'N'
        CHECK (excluded IN ('Y', 'N')),
    notes TEXT,
    active INTEGER NOT NULL DEFAULT 1
        CHECK (active IN (0, 1)),
    FOREIGN KEY (source_id) REFERENCES sources(source_id)
);

CREATE UNIQUE INDEX servers_source_name_location
    ON servers (source_id, server_name, server_location);
```

| Column | SQLite type | Meaning |
| --- | --- | --- |
| `server_id` | `TEXT` | Provider-assigned server ID. Historical rows use `legacy-*` IDs until matched by the server updater. |
| `source_id` | `INTEGER` | Foreign key to `sources.source_id`. |
| `server_name` | `TEXT` | Provider/server name. |
| `server_location` | `TEXT` | Server city and region/state. |
| `server_country` | `TEXT` | Server country. |
| `excluded` | `TEXT` | `Y` when the server should be excluded, otherwise `N`. |
| `notes` | `TEXT` | Optional reason or operational note for an excluded server. |
| `active` | `INTEGER` | `1` when present in the latest successful server refresh; only active Ookla rows are selected. |

For example, exclude an Ookla server and document why:

```sql
UPDATE servers
SET excluded = 'Y',
    notes = 'Excluded from automated test selection'
WHERE server_id = '34326';
```

### `results`

This is the schema maintained by `process-results.sh`. Existing databases are
migrated to add `run_id` when the processor next runs:

```sql
CREATE TABLE [results] (
    [timestamp] TEXT,
    [ping] FLOAT,
    [download] FLOAT,
    [upload] FLOAT,
    [source_id] INTEGER,
    [run_id] TEXT NOT NULL DEFAULT '',
    [server_id] TEXT,
    FOREIGN KEY (source_id) REFERENCES sources(source_id),
    FOREIGN KEY (server_id) REFERENCES servers(server_id)
);

CREATE UNIQUE INDEX a
    ON results (timestamp, source_id, run_id);
```

| Column | SQLite type | Meaning |
| --- | --- | --- |
| `timestamp` | `TEXT` | Test time. Ookla and Cloudflare JSON use ISO 8601 timestamps; script-generated failure records use `YYYYMMDD-HHMMSS`. |
| `ping` | `FLOAT` | Ping/latency in milliseconds. It may be `NULL` for a script failure record. |
| `download` | `FLOAT` | Download throughput in megabits per second. Ookla conversion is bytes per second multiplied by `0.000008`. |
| `upload` | `FLOAT` | Upload throughput in megabits per second. Ookla conversion is bytes per second multiplied by `0.000008`. |
| `source_id` | `INTEGER` | Foreign key to `sources.source_id`. |
| `run_id` | `TEXT` | Process ID identifying the test run; distinguishes simultaneous tests with the same timestamp and source. Older imported records use an empty string. |
| `server_id` | `TEXT` | Foreign key to `servers.server_id`, or `NULL` for tests without a server. |

The primary identity used for upserts is the combination of `timestamp`,
`source_id`, and `run_id`. Reprocessing the same result updates an existing
row, while simultaneous runs remain distinct.

Failure records created by `speedtest.sh` have a zero download/upload value,
a `NULL` ping, and a `source_id` that resolves to `source_name = "Script"`.
Their timestamp uses `YYYYMMDD-HHMMSS`; `run_id` distinguishes runs in the same
second.

Example queries:

```sql
-- Latest recorded tests
SELECT r.timestamp, s.source_name, r.ping, r.download, r.upload
FROM results AS r
JOIN sources AS s ON s.source_id = r.source_id
ORDER BY timestamp DESC
LIMIT 20;

-- Ookla tests by server
SELECT sv.server_name, sv.server_location, count(*) AS test_count,
       avg(r.download) AS avg_download_mbps,
       avg(r.upload) AS avg_upload_mbps
FROM results AS r
JOIN sources AS s ON s.source_id = r.source_id
JOIN servers AS sv ON sv.server_id = r.server_id
WHERE s.source_name = 'Ookla'
GROUP BY sv.server_name, sv.server_location
ORDER BY test_count DESC;

-- Counts and averages by provider
SELECT s.source_name,
       count(*) AS test_count,
       avg(ping) AS avg_ping_ms,
       avg(download) AS avg_download_mbps,
       avg(upload) AS avg_upload_mbps
FROM results AS r
JOIN sources AS s ON s.source_id = r.source_id
GROUP BY s.source_name;
```

### `missing_period`

```sql
CREATE TABLE [missing_period] (
    [timestamp] TEXT,
    PRIMARY KEY (timestamp)
);
```

| Column | SQLite type | Meaning |
| --- | --- | --- |
| `timestamp` | `TEXT` | Timestamp of a period that has no corresponding result. The column is the table primary key. |

This table is not read or written by the scripts in this repository. It may
have been used by an external reporting or gap-detection workflow.

## Normalized JSON

`process-results.sh` upserts every non-empty `*.json` file in the selected
directory. In addition to provider fields, imported JSON should contain these
keys:

```json
{
  "source": "Ookla",
  "run_id": "12345",
  "timestamp": "2026-11-28T12:00:00Z",
  "ping": 12.4,
  "download": 345.2,
  "upload": 28.1,
  "server_id": "34326",
  "server_name": "Example",
  "server_location": "Example City"
}
```

All numeric values are represented as JSON numbers. `server_name` and
`server_location` are optional. The processor resolves the JSON `source` value
to `sources.source_id` and the `server_id` value to `servers.server_id` before
upserting the row in `results`. For older JSON without `server_id`, the processor
can match `server_name` and `server_location` to the server catalog. Older JSON
without `run_id` is imported with an empty run ID.

When pointed at an older database that still has a text `source` column,
`process-results.sh` creates `sources` and migrates `results` to `source_id`
before processing JSON files. Missing legacy server columns are migrated as
`NULL`; migration errors abort the transaction so the previous results remain
intact.

## Dependencies

- `awk` - text processing
- `cat`, `install`, `mv`, `rm`, `tar` - usually pre-installed
- `cfspeedtest` - Cloudflare speed test CLI
- `gpg` - optional; GNU Privacy Guard
- `gzip` and `gunzip` - archive compression
- `jq` - JSON processing
- `realpath` - GNU or compatible implementation
- `mktemp` - temporary file creation
- `sqlite3` - SQLite schema initialization, source lookup, and server catalog updates
- `ssh` and `rsync` - deployment
- `speedtest` - Ookla speed test CLI and live server-list source
- GNU `date` - archive month/year extraction

On macOS, GNU `date` can be installed with Homebrew coreutils. Some macOS
distributions name GNU tools with a `g` prefix; the scripts expect `date`,
`realpath`, and the existing command names to be available on `PATH`.

## Platform support

The scripts were tested on macOS Sequoia (15.3) with GNU Bash 5.2.37(1).
They should work on GNU/Linux systems that provide the dependencies above.
