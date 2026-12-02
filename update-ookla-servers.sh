#!/usr/bin/env bash

set -o nounset

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "${SCRIPT_DIR}/common.sh"

usage() {
    local status

    status=${1:-0}

    cat <<EOT 1>&2
Usage: update-ookla-servers.sh [-dh] [-b file] [-f file]

OPTIONS
=======
-b file   use <file> as SQLite database
-d        output debug information
-f file   read speedtest --servers output from <file>
-h        show help

EXAMPLES
========
speedtest --servers | update-ookla-servers.sh
$0 -f servers.txt -b /path/to/speedtest.db
EOT

    exit "${status}"
}

init_globals() {
    declare -Ag GLOBALS=(
        [DEBUG]='false'
        [DB]=''
        [INPUT]=''
        [TMP]=''
    )
}

process_options() {
    local OPTARG
    local OPTIND

    while getopts ":b:df:h" o; do
        case "${o}" in
        b)
            GLOBALS[DB]=${OPTARG}
            ;;
        d)
            GLOBALS[DEBUG]='true'
            ;;
        f)
            GLOBALS[INPUT]=${OPTARG}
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
    if [[ -z ${GLOBALS[DB]} ]]; then
        GLOBALS[DB]="${HOME}/results/speedtest.db"
    fi

    create_directories "$(dirname -- "${GLOBALS[DB]}")" || exit 1
}

cleanup() {
    if [[ -n ${GLOBALS[TMP]} && -f ${GLOBALS[TMP]} ]]; then
        rm -f "${GLOBALS[TMP]}"
    fi
}

dependency_check() {
    local dependency

    for dependency in cat awk install mktemp sqlite3; do
        check_for_dependency "${dependency}"
    done

    if [[ -z ${GLOBALS[INPUT]} && ! -p /dev/stdin ]]; then
        check_for_dependency speedtest
    fi
}

collect_input() {
    GLOBALS[TMP]=$(mktemp)

    if [[ -n ${GLOBALS[INPUT]} ]]; then
        if [[ ! -f ${GLOBALS[INPUT]} ]]; then
            printf 'Server input file does not exist: %s\n' "${GLOBALS[INPUT]}" >/dev/stderr
            exit 1
        fi
        cat "${GLOBALS[INPUT]}" >"${GLOBALS[TMP]}"
    elif [[ -p /dev/stdin ]]; then
        cat >"${GLOBALS[TMP]}"
    else
        if ! speedtest --servers >"${GLOBALS[TMP]}" 2>&1; then
            printf 'Unable to retrieve the Ookla server list.\n' >/dev/stderr
            return 1
        fi
    fi
}

initialize_database() {
    sqlite3_with_foreign_keys "${GLOBALS[DB]}" <<'SQL'
.bail on
CREATE TABLE IF NOT EXISTS sources (
    source_id INTEGER PRIMARY KEY,
    source_name TEXT NOT NULL UNIQUE
);

INSERT OR IGNORE INTO sources (source_name) VALUES ('Ookla');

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

    ensure_server_active_column "${GLOBALS[DB]}"
}

parse_servers() {
    awk '
        /^[[:space:]]*[0-9]+[[:space:]]/ {
            line=$0
            sub(/^[[:space:]]*/, "", line)
            split(line, first, /[[:space:]]+/)
            id=first[1]

            sub(/^[0-9]+[[:space:]]+/, "", line)
            n=split(line, parts, /[[:space:]][[:space:]]+/)
            name=""
            location=""
            country=""

            if (n >= 3) {
                name=parts[1]
                location=parts[2]
                country=parts[3]
                for (i=4; i<=n; i++) country=country " " parts[i]
            } else if (n == 2) {
                country=parts[2]

                if (parts[1] ~ /^Arkansas Research and Education Optical Network /) {
                    name="Arkansas Research and Education Optical Network"
                    location=substr(parts[1], length(name) + 2)
                } else if (parts[1] ~ /^Lake Region Technology & Communications /) {
                    name="Lake Region Technology & Communications"
                    location=substr(parts[1], length(name) + 2)
                }
            }

            if (name != "" && location != "" && country != "") {
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", location)
                printf "%s\t%s\t%s\t%s\n", id, name, location, country
            }
        }
    ' "${GLOBALS[TMP]}"
}

upsert_servers() {
    local id
    local name
    local location
    local country
    local source_id
    local legacy_id
    local escaped_name
    local escaped_location
    local escaped_country
    local parsed_servers
    local active_id_list
    local -a active_server_ids=()

    if ! source_id=$(sqlite3_with_foreign_keys "${GLOBALS[DB]}" "SELECT source_id FROM sources WHERE source_name='Ookla';") || [[ -z ${source_id} ]]; then
        printf 'Unable to resolve Ookla source in %s\n' "${GLOBALS[DB]}" >/dev/stderr
        return 1
    fi

    if ! parsed_servers=$(parse_servers) || [[ -z ${parsed_servers} ]]; then
        printf 'No valid server entries found in the server-list input.\n' >/dev/stderr
        return 1
    fi

    while IFS=$'\t' read -r id name location country; do
        [[ -z ${id} ]] && continue
        active_server_ids+=("${id}")

        escaped_name=${name//\'/\'\'}
        escaped_location=${location//\'/\'\'}
        escaped_country=${country//\'/\'\'}

        if ! legacy_id=$(sqlite3_with_foreign_keys "${GLOBALS[DB]}" \
            "SELECT server_id FROM servers WHERE source_id=${source_id} AND server_name='${escaped_name}' AND server_location='${escaped_location}' LIMIT 1;"); then
            printf 'Unable to check for existing server %s in %s\n' "${id}" "${GLOBALS[DB]}" >/dev/stderr
            return 1
        fi

        if [[ -n ${legacy_id} && ${legacy_id} != "${id}" ]]; then
            if ! sqlite3_with_foreign_keys "${GLOBALS[DB]}" <<SQL
.bail on
PRAGMA foreign_keys=OFF;
BEGIN IMMEDIATE;
UPDATE servers
SET server_id='${id}', server_country='${escaped_country}', active=1
WHERE server_id='${legacy_id}';
UPDATE results SET server_id='${id}' WHERE server_id='${legacy_id}';
COMMIT;
PRAGMA foreign_keys=ON;
SQL
            then
                printf 'Unable to update server %s in %s\n' "${id}" "${GLOBALS[DB]}" >/dev/stderr
                return 1
            fi
        elif [[ -n ${legacy_id} ]]; then
            if ! sqlite3_with_foreign_keys "${GLOBALS[DB]}" <<SQL
.bail on
UPDATE servers
SET server_country='${escaped_country}', active=1
WHERE server_id='${id}'
  AND source_id=${source_id};
SQL
            then
                printf 'Unable to update server %s in %s\n' "${id}" "${GLOBALS[DB]}" >/dev/stderr
                return 1
            fi
        else
            if ! sqlite3_with_foreign_keys "${GLOBALS[DB]}" <<SQL
.bail on
INSERT INTO servers
    (server_id, source_id, server_name, server_location, server_country, active)
VALUES
    ('${id}', ${source_id}, '${escaped_name}', '${escaped_location}', '${escaped_country}', 1)
ON CONFLICT(server_id) DO UPDATE SET
    source_id=excluded.source_id,
    server_name=excluded.server_name,
    server_location=excluded.server_location,
    server_country=excluded.server_country,
    active=1;
SQL
            then
                printf 'Unable to insert server %s into %s\n' "${id}" "${GLOBALS[DB]}" >/dev/stderr
                return 1
            fi
        fi

        debug "Updated Ookla server ${id}: ${name}, ${location}, ${country}"
    done <<<"${parsed_servers}"

    active_id_list=''
    for id in "${active_server_ids[@]}"; do
        active_id_list+="'${id}',"
    done
    active_id_list=${active_id_list%,}

    if ! sqlite3_with_foreign_keys "${GLOBALS[DB]}" <<SQL
.bail on
UPDATE servers
SET active=0
WHERE source_id=${source_id}
  AND server_id NOT IN (${active_id_list});
SQL
    then
        printf 'Unable to mark stale Ookla servers inactive in %s\n' "${GLOBALS[DB]}" >/dev/stderr
        return 1
    fi
}

main() {
    init_globals
    process_options "$@"
    set_defaults
    dependency_check
    collect_input || exit 1
    initialize_database || exit 1
    upsert_servers || exit 1
    cleanup
}

trap cleanup EXIT
main "$@"
