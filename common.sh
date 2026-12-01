#!/usr/bin/env bash

create_directories() {
    if ! install -d -m 0755 "$@"; then
        printf 'Unable to create directories: %s\n' "$*" >/dev/stderr
        return 1
    fi
}

debug() {
    if [[ ${GLOBALS[DEBUG]:-false} == 'true' ]]; then
        printf '%s\n' "$*"
    fi
}

check_for_dependency() {
    debug "Checking for dependency '$1'."

    if ! command -v "$1" &>/dev/null; then
        printf 'Dependency %s is missing.\n' "$1" >/dev/stderr
        exit 1
    fi
}

sqlite3_with_foreign_keys() {
    local database

    database=$1
    shift

    sqlite3 -cmd 'PRAGMA foreign_keys=ON;' "${database}" "$@"
}

ensure_server_active_column() {
    local database
    local table_exists
    local column_exists

    database=$1

    if ! table_exists=$(sqlite3_with_foreign_keys "${database}" \
        "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='servers';"); then
        return 1
    fi

    [[ ${table_exists} -eq 1 ]] || return 0

    if ! column_exists=$(sqlite3_with_foreign_keys "${database}" \
        "SELECT COUNT(*) FROM pragma_table_info('servers') WHERE name='active';"); then
        return 1
    fi

    if [[ ${column_exists} -eq 0 ]]; then
        sqlite3_with_foreign_keys "${database}" \
            "ALTER TABLE servers ADD COLUMN active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1));"
    fi
}
