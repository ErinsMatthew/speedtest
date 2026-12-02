#!/usr/bin/env bash

set -o nounset

usage() {
    local status

    status=${1:-0}

    cat <<EOT 1>&2
Usage: deploy.sh [-h] [-i key] [-t user@host] [-s] [-r] [-u]

OPTIONS
-------
-h        show help
-i key    SSH identity file (default: \$HOME/.ssh/id_speedtest)
-r        refresh the Ookla server catalog after deployment
-s        use sudo to set remote directory ownership and permissions
-t target SSH target (default: speedtest@pihole)
-u        install and enable systemd speedtest timers
EOT

    exit "${status}"
}

main() {
    local script_file
    local rsync_shell
    local remote_setup
    local dependency
    local option
    local OPTARG
    local OPTIND
    local -a script_files=()
    local -a filter_files=()
    local -a systemd_files=()
    local -a ssh_options=()

    local ssh_key
    local target
    local use_sudo
    local refresh_servers
    local install_systemd

    local script_dir

    ssh_key=${SPEEDTEST_SSH_KEY:-"${HOME}/.ssh/id_speedtest"}
    target=${SPEEDTEST_TARGET:-speedtest@pihole}
    use_sudo=false
    refresh_servers=false
    install_systemd=false

    while getopts ":hi:rst:u" option; do
        case "${option}" in
        h)
            usage 0
            ;;
        i)
            ssh_key=${OPTARG}
            ;;
        r)
            refresh_servers=true
            ;;
        s)
            use_sudo=true
            ;;
        t)
            target=${OPTARG}
            ;;
        u)
            install_systemd=true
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

    if [[ ! -r ${ssh_key} ]]; then
        printf 'SSH key is missing or unreadable: %s\n' "${ssh_key}" >/dev/stderr
        return 1
    fi

    for dependency in ssh rsync; do
        if ! command -v "${dependency}" >/dev/null 2>&1; then
            printf 'Dependency %s is missing.\n' "${dependency}" >/dev/stderr
            return 1
        fi
    done

    script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

    for script_file in "${script_dir}"/*.sh; do
        [[ -f ${script_file} ]] || continue
        [[ ${script_file##*/} == 'deploy.sh' ]] && continue
        script_files+=("${script_file}")
    done

    for script_file in "${script_dir}"/filters/*.jq; do
        [[ -f ${script_file} ]] || continue
        filter_files+=("${script_file}")
    done

    if [[ ${#script_files[@]} -eq 0 || ${#filter_files[@]} -eq 0 ]]; then
        printf 'Expected shell scripts and jq filters beside %s\n' \
            "${BASH_SOURCE[0]}" >/dev/stderr
        return 1
    fi

    if [[ ${install_systemd} == true ]]; then
        for script_file in "${script_dir}"/Systemd/*.service "${script_dir}"/Systemd/*.timer; do
            [[ -f ${script_file} ]] || continue
            systemd_files+=("${script_file}")
        done

        if [[ ${#systemd_files[@]} -eq 0 ]]; then
            printf 'Expected systemd units in %s/Systemd\n' "${script_dir}" >/dev/stderr
            return 1
        fi
    fi

    ssh_options=(-i "${ssh_key}")
    if [[ ${use_sudo} == true ]]; then
        ssh_options+=(-t)
        remote_setup='sudo install -d -m 0755 -o "$(id -un)" -g "$(id -gn)" "$HOME/bin" "$HOME/filters"'
    else
        remote_setup='install -d -m 0755 "$HOME/bin" "$HOME/filters"'
    fi
    if [[ ${install_systemd} == true ]]; then
        remote_setup+=' "$HOME/.config/systemd/user"'
    fi

    if ! ssh "${ssh_options[@]}" "${target}" "${remote_setup}"; then
        printf 'Unable to prepare remote directories on %s\n' "${target}" >/dev/stderr
        return 1
    fi

    printf -v rsync_shell 'ssh -i %q' "${ssh_key}"

    if ! rsync -av -e "${rsync_shell}" -- "${script_files[@]}" "${target}:~/bin/"; then
        printf 'Unable to deploy shell scripts to %s\n' "${target}" >/dev/stderr
        return 1
    fi

    if ! rsync -av -e "${rsync_shell}" -- "${filter_files[@]}" "${target}:~/filters/"; then
        printf 'Unable to deploy jq filters to %s\n' "${target}" >/dev/stderr
        return 1
    fi

    if [[ ${install_systemd} == true ]]; then
        if ! rsync -av -e "${rsync_shell}" -- "${systemd_files[@]}" \
            "${target}:~/.config/systemd/user/"; then
            printf 'Unable to deploy systemd units to %s\n' "${target}" >/dev/stderr
            return 1
        fi

        if ! ssh "${ssh_options[@]}" "${target}" \
            'systemctl --user daemon-reload &&
             systemctl --user enable --now ookla-speedtest.timer update-ookla-servers.timer'; then
            printf 'Scripts were deployed, but systemd timers could not be enabled on %s\n' \
                "${target}" >/dev/stderr
            return 1
        fi
    fi

    if [[ ${refresh_servers} == true ]]; then
        if ! ssh -i "${ssh_key}" "${target}" '"$HOME/bin/update-ookla-servers.sh"'; then
            printf 'Deployment succeeded, but the server catalog refresh failed on %s\n' "${target}" >/dev/stderr
            return 1
        fi
    fi
}

main "$@"
