#!/usr/bin/env bash

set -o nounset

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "${SCRIPT_DIR}/common.sh"

usage() {
    local status

    status=${1:-0}

    cat <<EOT 1>&2
Usage: process-results.sh [-dh] [-b file] [-r dir]

OPTIONS
=======
-b file   use <file> as output database
-d        output debug information
-h        show help
-r dir    use <dir> as output directory


EXAMPLES
========
# process result files in local directory
$ process-results.sh -r .

EOT

    exit "${status}"
}

init_globals() {
    declare -Ag GLOBALS=(
        [DEBUG]='false'  # -d
        [ERRORS_FILE]='' # -r
        [TIMESTAMP]=$(date "+%Y%m%d-%H%M%S")
        [PROCESSED_DIR]=''
        [RESULTS_DB]=''
        [RESULTS_DIR]=''
    )
}

set_filenames() {
    local results_dir

    results_dir=$1

    create_directories "${results_dir}" "${results_dir}/errors" \
        "${results_dir}/processed" "${results_dir}/results" || exit 1

    GLOBALS[RESULTS_DIR]=${results_dir}
    GLOBALS[PROCESSED_DIR]=${results_dir}/processed
    GLOBALS[ERRORS_FILE]=${results_dir}/errors/process.txt

    debug "Set base directory to '${results_dir}'."
}

process_options() {
    local OPTARG # set by getopts
    local OPTIND # set by getopts

    while getopts ":b:dhr:" o; do
        case "${o}" in
        b)
            GLOBALS[RESULTS_DB]=${OPTARG}

            debug "Set results database to ${GLOBALS[RESULTS_DB]}."
            ;;

        d)
            GLOBALS[DEBUG]='true'

            debug "Debug mode turned on."
            ;;

        r)
            local results_dir

            results_dir=${OPTARG}

            if [[ ! -d ${results_dir} ]]; then
                echo "Base directory is not actually a directory." >/dev/stderr

                exit 1
            else
                results_dir=$(realpath "${results_dir}")
            fi

            set_filenames "${results_dir}"
            ;;

        h)
            usage 0
            ;;

        :)
            printf 'Option -%s requires an argument.\n' "${OPTARG}" >/dev/stderr
            usage 2
            ;;

        \?)
            printf 'Invalid option: -%s\n' "${OPTARG}" >/dev/stderr
            usage 2
            ;;
        esac
    done

    shift $((OPTIND - 1))

    if [[ $# -gt 0 ]]; then
        printf 'Unexpected argument: %s\n' "$1" >/dev/stderr
        usage 2
    fi
}

set_defaults() {
    if [[ -z ${GLOBALS[ERRORS_FILE]} ]]; then
        set_filenames "${HOME}/results"
    fi

    if [[ -z ${GLOBALS[RESULTS_DB]} ]]; then
        GLOBALS[RESULTS_DB]="${GLOBALS[RESULTS_DIR]}/speedtest.db"
    fi
}

dependency_check() {
    local dependency

    local -a dependencies=(
        'cat'
        'install'
        'jq'
        'mktemp'
        'mv'
        'realpath'
        'rm'
        'sqlite3'
    )

    for dependency in "${dependencies[@]}"; do
        check_for_dependency "${dependency}"
    done
}

initialize_database() {
    local has_sources
    local result_columns
    local server_name_column
    local server_location_column
    local server_name_value
    local server_location_value
    local server_name_legacy
    local server_location_legacy
    local run_id_value

    has_sources=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sources';" 2>>"${GLOBALS[ERRORS_FILE]}") || return 1

    if [[ -z ${has_sources} ]]; then
        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<'SQL'
.bail on
CREATE TABLE sources (
    source_id INTEGER PRIMARY KEY,
    source_name TEXT NOT NULL UNIQUE
);
SQL
        then
            printf 'Unable to create sources table in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    fi

    result_columns=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" "SELECT group_concat(name, char(10)) FROM pragma_table_info('results');" 2>>"${GLOBALS[ERRORS_FILE]}") || return 1
    result_columns=$'\n'${result_columns}$'\n'

    if [[ ${result_columns} == *$'\nsource\n'* ]]; then
        server_name_value='NULL'
        server_location_value='NULL'
        run_id_value="''"
        if [[ ${result_columns} == *$'\nserver_name\n'* ]]; then
            server_name_value='r.server_name'
        fi
        if [[ ${result_columns} == *$'\nserver_location\n'* ]]; then
            server_location_value='r.server_location'
        fi
        if [[ ${result_columns} == *$'\nrun_id\n'* ]]; then
            run_id_value='r.run_id'
        fi

        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<SQL
.bail on
PRAGMA foreign_keys=OFF;
BEGIN IMMEDIATE;

INSERT INTO sources (source_name)
SELECT DISTINCT source
FROM results
WHERE source IS NOT NULL
ORDER BY source
ON CONFLICT(source_name) DO NOTHING;

CREATE TABLE results_new (
    timestamp TEXT,
    ping FLOAT,
    download FLOAT,
    upload FLOAT,
    source_id INTEGER,
    run_id TEXT NOT NULL DEFAULT '',
    server_name TEXT,
    server_location TEXT,
    FOREIGN KEY (source_id) REFERENCES sources(source_id)
);

INSERT INTO results_new
    (timestamp, ping, download, upload, source_id, run_id, server_name, server_location)
SELECT r.timestamp,
       r.ping,
       r.download,
       r.upload,
       s.source_id,
       ${run_id_value},
       ${server_name_value},
       ${server_location_value}
FROM results AS r
LEFT JOIN sources AS s ON s.source_name = r.source;

DROP TABLE results;
ALTER TABLE results_new RENAME TO results;
DROP INDEX IF EXISTS a;
CREATE UNIQUE INDEX a ON results (timestamp, source_id, run_id);

COMMIT;
PRAGMA foreign_keys=ON;
SQL
        then
            printf 'Unable to migrate legacy results table in %s; migration was rolled back\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    elif [[ ${result_columns} == $'\n\n' ]]; then
        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<'SQL'
.bail on
CREATE TABLE results (
    timestamp TEXT,
    ping FLOAT,
    download FLOAT,
    upload FLOAT,
    source_id INTEGER,
    run_id TEXT NOT NULL DEFAULT '',
    server_name TEXT,
    server_location TEXT,
    FOREIGN KEY (source_id) REFERENCES sources(source_id)
);
CREATE UNIQUE INDEX a ON results (timestamp, source_id, run_id);
SQL
        then
            printf 'Unable to initialize results table in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    fi

    result_columns=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" "SELECT group_concat(name, char(10)) FROM pragma_table_info('results');" 2>>"${GLOBALS[ERRORS_FILE]}") || return 1
    result_columns=$'\n'${result_columns}$'\n'
    if [[ ${result_columns} != *$'\nrun_id\n'* ]]; then
        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<'SQL'
.bail on
BEGIN IMMEDIATE;
ALTER TABLE results ADD COLUMN run_id TEXT NOT NULL DEFAULT '';
DROP INDEX IF EXISTS a;
CREATE UNIQUE INDEX a ON results (timestamp, source_id, run_id);
COMMIT;
SQL
        then
            printf 'Unable to add run_id to results in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    fi

    if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<'SQL'
.bail on
CREATE TABLE IF NOT EXISTS servers (
    server_id TEXT PRIMARY KEY,
    source_id INTEGER NOT NULL,
    server_name TEXT NOT NULL,
    server_location TEXT NOT NULL,
    server_country TEXT,
    excluded TEXT NOT NULL DEFAULT 'N' CHECK (excluded IN ('Y', 'N')),
    notes TEXT,
    active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)),
    FOREIGN KEY (source_id) REFERENCES sources(source_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS servers_source_name_location
    ON servers (source_id, server_name, server_location);
SQL
    then
        printf 'Unable to initialize servers table in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi

    if ! ensure_server_active_column "${GLOBALS[RESULTS_DB]}"; then
        printf 'Unable to add active status to servers in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi

    result_columns=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" "SELECT group_concat(name, char(10)) FROM pragma_table_info('results');" 2>>"${GLOBALS[ERRORS_FILE]}") || return 1
    result_columns=$'\n'${result_columns}$'\n'

    if [[ ${result_columns} == *$'\nserver_name\n'* ]]; then
        server_name_column='NULL'
        server_location_column='NULL'
        server_name_legacy='NULL'
        server_location_legacy='NULL'
        if [[ ${result_columns} == *$'\nserver_name\n'* ]]; then
            server_name_column='r.server_name'
            server_name_legacy='server_name'
        fi
        if [[ ${result_columns} == *$'\nserver_location\n'* ]]; then
            server_location_column='r.server_location'
            server_location_legacy='server_location'
        fi

        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<SQL
.bail on
PRAGMA foreign_keys=OFF;
BEGIN IMMEDIATE;

INSERT OR IGNORE INTO servers
    (server_id, source_id, server_name, server_location)
SELECT 'legacy-' || printf('%02d', row_number() OVER (ORDER BY server_name, server_location)),
       source_id,
       server_name,
       server_location
FROM (
    SELECT DISTINCT source_id,
           ${server_name_legacy} AS server_name,
           ${server_location_legacy} AS server_location
    FROM results
    WHERE ${server_name_legacy} IS NOT NULL
      AND ${server_location_legacy} IS NOT NULL
);

CREATE TABLE results_servers_new (
    timestamp TEXT,
    ping FLOAT,
    download FLOAT,
    upload FLOAT,
    source_id INTEGER,
    run_id TEXT NOT NULL DEFAULT '',
    server_id TEXT,
    FOREIGN KEY (source_id) REFERENCES sources(source_id),
    FOREIGN KEY (server_id) REFERENCES servers(server_id)
);

INSERT INTO results_servers_new
    (timestamp, ping, download, upload, source_id, run_id, server_id)
SELECT r.timestamp,
       r.ping,
       r.download,
       r.upload,
       r.source_id,
       r.run_id,
       s.server_id
FROM results AS r
JOIN servers AS s
  ON s.source_id = r.source_id
 AND s.server_name = ${server_name_column}
 AND s.server_location = ${server_location_column};

INSERT INTO results_servers_new
    (timestamp, ping, download, upload, source_id, run_id, server_id)
SELECT r.timestamp, r.ping, r.download, r.upload, r.source_id, r.run_id, NULL
FROM results AS r
WHERE ${server_name_column} IS NULL
   OR ${server_location_column} IS NULL
   OR NOT EXISTS (
       SELECT 1
       FROM servers AS s
       WHERE s.source_id = r.source_id
         AND s.server_name = ${server_name_column}
         AND s.server_location = ${server_location_column}
   );

DROP TABLE results;
ALTER TABLE results_servers_new RENAME TO results;
CREATE UNIQUE INDEX a ON results (timestamp, source_id, run_id);

COMMIT;
PRAGMA foreign_keys=ON;
SQL
        then
            printf 'Unable to migrate legacy server fields in %s; migration was rolled back\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    fi

    if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<'SQL'
.bail on
CREATE TABLE IF NOT EXISTS missing_period (
    timestamp TEXT PRIMARY KEY
);
SQL
    then
        printf 'Unable to initialize missing_period table in %s\n' "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi
}

process_file() {
    local file
    local source_name
    local source_id
    local server_id
    local server_name
    local server_location
    local run_id
    local server_exists
    local escaped_source_name
    local escaped_server_name
    local escaped_server_location
    local normalized_file
    local insert_statement

    file=$1

    debug "Processing ${file}."

    if [[ -s ${file} ]]; then
        if ! source_name=$(jq -r '.source // empty' "${file}" 2>>"${GLOBALS[ERRORS_FILE]}"); then
            printf 'Unable to read source from %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if [[ -z ${source_name} ]]; then
            printf 'Missing source in %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        escaped_source_name=${source_name//\'/\'\'}
        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" \
            "INSERT OR IGNORE INTO sources (source_name) VALUES ('${escaped_source_name}');" 2>>"${GLOBALS[ERRORS_FILE]}"; then
            printf 'Unable to insert source %s into %s\n' "${source_name}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if ! source_id=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" \
            "SELECT source_id FROM sources WHERE source_name = '${escaped_source_name}';" 2>>"${GLOBALS[ERRORS_FILE]}") || [[ -z ${source_id} ]]; then
            printf 'Unable to resolve source %s in %s\n' "${source_name}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if ! server_id=$(jq -r '.server_id // empty' "${file}") ||
            ! server_name=$(jq -r '.server_name // empty' "${file}") ||
            ! server_location=$(jq -r '.server_location // empty' "${file}") ||
            ! run_id=$(jq -r '.run_id // empty' "${file}"); then
            printf 'Unable to read result fields from %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if [[ -n ${server_id} && -n ${server_name} && -n ${server_location} ]]; then
            escaped_server_name=${server_name//\'/\'\'}
            escaped_server_location=${server_location//\'/\'\'}
            if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<SQL
INSERT INTO servers
    (server_id, source_id, server_name, server_location)
VALUES
    ('${server_id//\'/\'\'}', ${source_id}, '${escaped_server_name}', '${escaped_server_location}')
ON CONFLICT(server_id) DO UPDATE SET
    source_id=excluded.source_id,
    server_name=excluded.server_name,
    server_location=excluded.server_location;
SQL
            then
                printf 'Unable to insert server %s into %s\n' "${server_id}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
                return 1
            fi
        elif [[ -n ${server_name} && -n ${server_location} ]]; then
            escaped_server_name=${server_name//\'/\'\'}
            escaped_server_location=${server_location//\'/\'\'}
            if ! server_id=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" \
                "SELECT server_id FROM servers WHERE source_id=${source_id} AND server_name='${escaped_server_name}' AND server_location='${escaped_server_location}' LIMIT 1;" 2>>"${GLOBALS[ERRORS_FILE]}"); then
                printf 'Unable to resolve server %s (%s) in %s\n' "${server_name}" "${server_location}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
                return 1
            fi
        elif [[ -n ${server_id} ]]; then
            if ! server_exists=$(sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" \
                "SELECT COUNT(*) FROM servers WHERE server_id='${server_id//\'/\'\'}' AND source_id=${source_id};" 2>>"${GLOBALS[ERRORS_FILE]}"); then
                printf 'Unable to verify server %s in %s\n' "${server_id}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
                return 1
            fi
            if [[ ${server_exists} -ne 1 ]]; then
                printf 'Server %s is not present in %s and has no metadata to add it\n' "${server_id}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
                return 1
            fi
        fi

        if ! normalized_file=$(mktemp "${GLOBALS[RESULTS_DIR]}/.normalized-XXXXXX.json"); then
            printf 'Unable to create normalized temporary file in %s\n' "${GLOBALS[RESULTS_DIR]}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if ! jq --argjson source_id "${source_id}" \
            --arg server_id "${server_id}" \
            --arg run_id "${run_id}" \
            '{timestamp, ping, download, upload, source_id: $source_id, run_id: $run_id, server_id: (if $server_id == "" then null else $server_id end)}' \
            "${file}" >"${normalized_file}" 2>>"${GLOBALS[ERRORS_FILE]}"; then
            printf 'Unable to normalize result %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            rm -f "${normalized_file}"
            return 1
        fi

        if ! insert_statement=$(jq -r '
            def sql_literal:
                if . == null then "NULL"
                elif type == "number" then tostring
                elif type == "string" then "\u0027" + gsub("\u0027"; "\u0027\u0027") + "\u0027"
                else error("unsupported SQLite value type")
                end;
            if (.timestamp | type) != "string" then error("timestamp must be a string")
            elif (.source_id | type) != "number" then error("source_id must be a number")
            elif (.run_id | type) != "string" then error("run_id must be a string")
            elif any([.ping, .download, .upload][]; . != null and (type != "number")) then error("metrics must be numbers or null")
            elif .server_id != null and (.server_id | type) != "string" then error("server_id must be a string or null")
            else
                "INSERT INTO results (timestamp, ping, download, upload, source_id, run_id, server_id) VALUES (" +
                ([.timestamp, .ping, .download, .upload, .source_id, .run_id, .server_id] |
                 map(sql_literal) | join(", ")) +
                ") ON CONFLICT(timestamp, source_id, run_id) DO UPDATE SET " +
                "ping=excluded.ping, download=excluded.download, upload=excluded.upload, " +
                "server_id=excluded.server_id;"
            end
        ' "${normalized_file}" 2>>"${GLOBALS[ERRORS_FILE]}"); then
            printf 'Unable to create SQLite statement for result %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            rm -f "${normalized_file}"
            return 1
        fi

        if ! sqlite3_with_foreign_keys "${GLOBALS[RESULTS_DB]}" <<<"${insert_statement}" 2>>"${GLOBALS[ERRORS_FILE]}"; then
            printf 'Unable to import result %s into %s\n' "${file}" "${GLOBALS[RESULTS_DB]}" >>"${GLOBALS[ERRORS_FILE]}"
            rm -f "${normalized_file}"
            return 1
        fi

        if ! mv -f "${file}" "${GLOBALS[PROCESSED_DIR]}"; then
            printf 'Unable to move processed result %s into %s\n' "${file}" "${GLOBALS[PROCESSED_DIR]}" >>"${GLOBALS[ERRORS_FILE]}"
            rm -f "${normalized_file}"
            return 1
        fi

        rm -f "${normalized_file}" || return 1
    else
        echo "Removing zero byte file: ${file}" >>"${GLOBALS[ERRORS_FILE]}"

        rm "${file}" || return 1
    fi
}

process_files() {
    if [[ -d ${GLOBALS[RESULTS_DIR]} ]]; then
        local file
        local input_dir
        local error_code

        error_code=0

        for input_dir in "${GLOBALS[RESULTS_DIR]}" "${GLOBALS[RESULTS_DIR]}/results"; do
            for file in "${input_dir}"/*.json; do
                if [[ ! -e ${file} ]]; then
                    debug "Skipping missing file ${file}."

                    continue
                fi

                file=$(realpath "${file}")

                process_file "${file}" || error_code=1
            done
        done

        return "${error_code}"
    else
        printf 'Results directory is not valid: %s\n' "${GLOBALS[RESULTS_DIR]}" >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi
}

main() {
    init_globals

    process_options "$@"

    set_defaults

    dependency_check

    initialize_database || exit 1

    process_files || exit 1
}

main "$@"
