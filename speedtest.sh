#!/usr/bin/env bash

set -o nounset

usage() {
    cat <<EOT 1>&2
Usage: speedtest.sh [-dh] [-r dir] -c | -o

OPTIONS
=======
-c        run Cloudflare speed test
-d        output debug information
-h        show help
-o        run Ookla speed test
-r dir    use <dir> as output directory
-x ids    comma-separated list of server IDs to exclude from Ookla speed test

EXAMPLES
========
# run Cloudflare speed test, with output in current directory
$ speedtest.sh -c -r .

EOT

    exit
}

init_globals() {
    declare -Ag GLOBALS=(
        [DEBUG]='false' # -d
        [SOURCE]=''     # -c or -o
        [MAX_TRIES]=3
        [RETRY_DELAY]=15
        [BYTE_TO_MEGABIT]=0.000008
        [ERRORS_FILE]='' # -r
        [TIMESTAMP]=$(date "+%Y%m%d-%H%M%S")
        [RAW_RESULTS_FILE]=''  # -r
        [RESULTS_FILE]=''      # -r
        [OOKLA_EXCLUDE_IDS]='' # -x
    )
}

debug() {
    if [[ ${GLOBALS[DEBUG]} == 'true' ]]; then
        echo "$@"
    fi
}

set_filenames() {
    local results_dir

    results_dir=$1

    mkdir -p "${results_dir}/errors"
    mkdir -p "${results_dir}/raw"

    GLOBALS[ERRORS_FILE]=${results_dir}/errors/speedtest.txt
    GLOBALS[RAW_RESULTS_FILE]=${results_dir}/raw/results-${GLOBALS[TIMESTAMP]}.json
    GLOBALS[RESULTS_FILE]=${results_dir}/results-${GLOBALS[TIMESTAMP]}.json

    debug "Set base directory to '${results_dir}'."
}

process_options() {
    local OPTARG # set by getopts
    local OPTIND # set by getopts

    [[ $# -eq 0 ]] && usage

    while getopts ":cdhor:x:" o; do
        case "${o}" in
        c)
            if [[ -n ${GLOBALS[SOURCE]} ]]; then
                usage
            else
                GLOBALS[SOURCE]='Cloudflare'

                GLOBALS[JQ_FILTER]='{ source: "Cloudflare", timestamp: .version.time | todate, ping: .latency_ms.value, download: .["90th_percentile_download_speed"].value, upload: .["90th_percentile_upload_speed"].value }'

                debug "Performing speed test via Cloudflare."
            fi
            ;;

        d)
            GLOBALS[DEBUG]='true'

            debug "Debug mode turned on."
            ;;

        o)
            if [[ -n ${GLOBALS[SOURCE]} ]]; then
                usage
            else
                GLOBALS[SOURCE]='Ookla'

                # shellcheck disable=SC2016
                GLOBALS[JQ_FILTER]=$(printf '( %s | tonumber ) as $byteToMbit | { source: "Ookla", timestamp: .timestamp, ping: .ping.latency, download: ( .download.bandwidth * $byteToMbit ), upload: ( .upload.bandwidth * $byteToMbit ), server_name: .server.name, server_location: .server.location }' "${GLOBALS[BYTE_TO_MEGABIT]}")

                debug "Performing speed test via Ookla."
            fi
            ;;

        r)
            local results_dir

            results_dir=${OPTARG}

            if [[ ! -d ${results_dir} ]]; then
                echo "Base directory is not actually a directory." >/dev/stderr

                exit
            else
                results_dir=$(realpath "${results_dir}")
            fi

            set_filenames "${results_dir}"
            ;;

        x)
            GLOBALS[OOKLA_EXCLUDE_IDS]=${OPTARG}

            debug "Excluding Ookla server IDs: ${GLOBALS[OOKLA_EXCLUDE_IDS]}"
            ;;

        h | *)
            usage
            ;;
        esac
    done

    shift $((OPTIND - 1))

    if [[ -z "${GLOBALS[SOURCE]}" ]]; then
        usage
    fi
}

set_defaults() {
    if [[ -z ${GLOBALS[ERRORS_FILE]} || -z ${GLOBALS[RAW_RESULTS_FILE]} || -z ${GLOBALS[RESULTS_FILE]} ]]; then
        set_filenames '/home/speedtest/results'
    fi
}

check_for_dependency() {
    debug "Checking for dependency '$1'."

    if ! command -v "$1" &>/dev/null; then
        printf 'Dependency %s is missing.\n' "$1" >/dev/stderr

        exit
    fi
}

dependency_check() {
    local dependency

    local -a dependencies=(
        'cat'
        'jq'
        'mkdir'
        'realpath'
        'awk'
    )

    case ${GLOBALS[SOURCE]} in
    Cloudflare)
        dependencies+=('cfspeedtest')
        ;;

    Ookla)
        dependencies+=('speedtest')
        ;;
    esac

    for dependency in "${dependencies[@]}"; do
        check_for_dependency "${dependency}"
    done
}

run_ookla_speedtest() {
    local server_list
    local server_id_list
    local server_id
    local excluded_id
    local candidate_id
    local is_excluded
    local server_index
    local -a excluded_ids=()
    local -a candidate_ids=()

    if [[ -n ${GLOBALS[OOKLA_EXCLUDE_IDS]} ]]; then
        IFS=',' read -r -a excluded_ids <<<"${GLOBALS[OOKLA_EXCLUDE_IDS]}"
    fi

    for excluded_id in "${excluded_ids[@]}"; do
        if [[ ! ${excluded_id} =~ ^[0-9]+$ ]]; then
            printf 'Invalid Ookla server ID exclusion: %s\n' "${excluded_id}" >>"${GLOBALS[ERRORS_FILE]}"
            return 1
        fi
    done

    if ! server_list=$(speedtest --servers); then
        printf 'Unable to retrieve the Ookla server list.\n' >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi

    server_id_list=$(awk '$1 ~ /^[0-9]+$/ { print $1 }' <<<"${server_list}")

    debug "Available Ookla servers: ${server_list}"

    while read -r candidate_id; do
        [[ -z ${candidate_id} ]] && continue

        is_excluded='false'
        for excluded_id in "${excluded_ids[@]}"; do
            if [[ ${candidate_id} == "${excluded_id}" ]]; then
                is_excluded='true'
                break
            fi
        done

        if [[ ${is_excluded} == 'false' ]]; then
            candidate_ids+=("${candidate_id}")
        fi
    done <<<"${server_id_list}"

    if [[ ${#candidate_ids[@]} -eq 0 ]]; then
        printf 'No Ookla servers remain after applying exclusions.\n' >>"${GLOBALS[ERRORS_FILE]}"
        return 1
    fi

    server_index=$((RANDOM % ${#candidate_ids[@]}))
    server_id=${candidate_ids[$server_index]}

    debug "Selected Ookla server ID: ${server_id}"

    speedtest --server-id="${server_id}" \
        --format=json \
        --accept-license \
        --accept-gdpr >"${GLOBALS[RAW_RESULTS_FILE]}" 2>>"${GLOBALS[ERRORS_FILE]}"
}

run_speedtest() {
    case ${GLOBALS[SOURCE]} in
    Cloudflare)
        cfspeedtest --json >"${GLOBALS[RAW_RESULTS_FILE]}" 2>>"${GLOBALS[ERRORS_FILE]}"
        ;;

    Ookla)
        run_ookla_speedtest
        ;;
    esac
}

format_response() {
    local error_code

    error_code=$1

    if [[ ${error_code} -ne 0 ]]; then
        # insert zeros if failed
        echo "{\"source\":\"Script\",\"timestamp\":\"${GLOBALS[TIMESTAMP]}\",\"ping\":null,\"download\":0,\"upload\":0}" >"${GLOBALS[RESULTS_FILE]}"
    else
        jq "${GLOBALS[JQ_FILTER]}" "${GLOBALS[RAW_RESULTS_FILE]}" >"${GLOBALS[RESULTS_FILE]}" 2>>"${GLOBALS[ERRORS_FILE]}"
    fi
}

main() {
    local error_code

    error_code=0

    init_globals

    process_options "$@"

    set_defaults

    dependency_check

    for ((i = 1; i <= GLOBALS[MAX_TRIES]; i++)); do
        run_speedtest

        error_code=$?

        if [[ ${error_code} -ne 0 ]]; then
            printf '%s: There was an error running speed test for %s.\r\nTry %d: Error Code: %s' "${GLOBALS[TIMESTAMP]}" "${GLOBALS[SOURCE]}" "${i}" "${error_code}" >>"${GLOBALS[ERRORS_FILE]}"

            if [[ $i -lt ${GLOBALS[MAX_TRIES]} ]]; then
                # wait RETRY_DELAY seconds and fall through to retry
                sleep "${GLOBALS[RETRY_DELAY]}"
            fi
        else
            break
        fi
    done

    format_response "${error_code}"
}

main "$@"
