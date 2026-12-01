#!/usr/bin/env bash

set -o nounset

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "${SCRIPT_DIR}/common.sh"

usage() {
    local status

    status=${1:-0}

    cat <<EOT 1>&2
Usage: archive-results.sh [-dh] [-r dir]

OPTIONS
=======
-d        output debug information
-h        show help
-r dir    use <dir> as output directory


EXAMPLES
========
# archive result files in local directory
$ archive-results.sh -r .

EOT

    exit "${status}"
}

init_globals() {
    declare -Ag GLOBALS=(
        [DEBUG]='false'  # -d
        [ERRORS_FILE]='' # -r
        [PROCESSED_DIR]=''
        [RAW_DIR]=''
    )
}

set_filenames() {
    local results_dir

    results_dir=$1

    create_directories "${results_dir}" "${results_dir}/errors" \
        "${results_dir}/processed" "${results_dir}/raw" || exit 1

    GLOBALS[PROCESSED_DIR]=${results_dir}/processed
    GLOBALS[RAW_DIR]=${results_dir}/raw
    GLOBALS[ERRORS_FILE]=${results_dir}/errors/archive.txt

    debug "Set base directory to '${results_dir}'."
}

process_options() {
    local OPTARG # set by getopts
    local OPTIND # set by getopts

    while getopts ":dhr:" o; do
        case "${o}" in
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
}

dependency_check() {
    local dependency

    local -a dependencies=(
        'cat'
        'cut'
        'date'
        'gzip'
        'gunzip'
        'install'
        'realpath'
        'rm'
        'tar'
    )

    for dependency in "${dependencies[@]}"; do
        check_for_dependency "${dependency}"
    done
}

get_year_month() {
    date --date="$(basename "${file}" | cut -d - -f 2)" '+year=%Y%nmonth=%m'
}

archive_file() {
    local path
    local file

    local compressed_archive_file
    local uncompressed_archive_file

    declare -A file_year_month

    path=$1
    file=$2

    debug "Archiving ${file} in ${path}."

    if [[ -s ${file} ]]; then
        while IFS="=" read -r key value; do
            file_year_month["${key}"]="${value}"
        done < <(get_year_month "${file}")

        debug "file_year_month = ${file_year_month[*]}"

        uncompressed_archive_file="${path}/${file_year_month[year]}-${file_year_month[month]}.tar"
        compressed_archive_file="${uncompressed_archive_file}.gz"

        debug "compressed_archive_file = ${compressed_archive_file}"

        if [[ -f ${compressed_archive_file} ]]; then
            debug "Uncompressing ${compressed_archive_file}"

            if ! gunzip "${compressed_archive_file}"; then
                printf 'Unable to decompress archive: %s\n' "${compressed_archive_file}" >>"${GLOBALS[ERRORS_FILE]}"
                return 1
            fi
        fi

        if ! tar -r -f "${uncompressed_archive_file}" "${file}"; then
            printf 'Unable to append %s to archive %s\n' "${file}" "${uncompressed_archive_file}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        if ! rm "${file}"; then
            printf 'Unable to remove archived source file: %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi

        debug "Archived ${file}."
    else
        echo "Removing zero byte file: ${file}" >>"${GLOBALS[ERRORS_FILE]}"

        rm "${file}"
    fi
}

archive_files() {
    local paths
    local path
    local file
    local error_code

    error_code=0

    paths=("${GLOBALS[PROCESSED_DIR]}" "${GLOBALS[RAW_DIR]}")

    for path in "${paths[@]}"; do
        if [[ -d ${path} ]]; then
            for file in "${path}"/*.json; do
                if [[ ! -e ${file} ]]; then
                    debug "Skipping missing file ${file}."

                    continue
                fi

                file=$(realpath "${file}")

                archive_file "${path}" "${file}" || error_code=1
            done
        else
            debug "Not archiving files as results directory is not valid: ${path}"
        fi
    done

    return "${error_code}"
}

compress_archives() {
    local paths
    local path
    local file
    local error_code

    error_code=0
    paths=("${GLOBALS[PROCESSED_DIR]}" "${GLOBALS[RAW_DIR]}")

    for path in "${paths[@]}"; do
        if [[ -d ${path} ]]; then
            for file in "${path}"/*.tar; do
                if [[ ! -e ${file} ]]; then
                    debug "Skipping missing file ${file}."

                    continue
                fi

                file=$(realpath "${file}")

                if ! gzip "${file}"; then
                    printf 'Unable to compress archive: %s\n' "${file}" >>"${GLOBALS[ERRORS_FILE]}"
                    error_code=1
                fi
            done
        else
            debug "Not compressing archives as results directory is not valid: ${path}"
        fi
    done

    return "${error_code}"
}

main() {
    init_globals

    process_options "$@"

    set_defaults

    dependency_check

    archive_files || return 1

    compress_archives
}

main "$@"
