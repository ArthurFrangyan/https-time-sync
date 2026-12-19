#!/usr/bin/env bash
# Interactive and command-driven CLI manager for https-time-sync.
# Can be run directly from the source repository or embedded inside the single-file CLI bundle.
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

PAYLOAD_DIR="${HTTPS_TIME_SYNC_PAYLOAD_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
ROOT_PREFIX="${HTTPS_TIME_SYNC_ROOT:-}"

C_BOLD=""
C_GREEN=""
C_YELLOW=""
C_RED=""
C_CYAN=""
C_DIM=""
C_RESET=""

if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
    C_BOLD=$'\033[1m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
    C_CYAN=$'\033[36m'
    C_DIM=$'\033[2m'
    C_RESET=$'\033[0m'
fi

extract_version() {
    local file="$1"
    local line
    if [[ ! -r "$file" ]]; then
        printf ''
        return 0
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^(readonly[[:space:]]+)?VERSION=\"([^\"]+)\" ]]; then
            printf '%s' "${BASH_REMATCH[2]}"
            return 0
        fi
    done < "$file"
    printf ''
}

BUNDLED_VERSION="$(extract_version "${PAYLOAD_DIR}/bin/https-time-sync")"
BUNDLED_VERSION="${BUNDLED_VERSION:-unknown}"

installed_bin() {
    printf '%s/usr/local/bin/https-time-sync' "$ROOT_PREFIX"
}

active_bin() {
    local ib
    ib="$(installed_bin)"
    if [[ -x "$ib" ]]; then
        printf '%s' "$ib"
    else
        printf '%s/bin/https-time-sync' "$PAYLOAD_DIR"
    fi
}

installed_state() {
    local ib
    ib="$(installed_bin)"
    if [[ ! -f "$ib" && ! -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.service" ]]; then
        printf 'none'
        return 0
    fi
    local iv
    iv="$(extract_version "$ib")"
    if [[ -z "$iv" ]]; then
        printf 'legacy'
    elif [[ "$iv" != "$BUNDLED_VERSION" ]]; then
        printf 'outdated:%s' "$iv"
    else
        printf 'current:%s' "$iv"
    fi
}

run_privileged() {
    if [[ -n "$ROOT_PREFIX" || "${EUID}" -eq 0 ]]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        if [[ -t 0 ]]; then
            sudo "$@"
        elif sudo -n true 2>/dev/null; then
            sudo -n "$@"
        else
            printf '%sERROR:%s Administrator privileges required (non-interactive shell cannot prompt for sudo).\n' "$C_RED" "$C_RESET" >&2
            printf '  Fix: sudo bash %s ...\n' "$(basename "${HTTPS_TIME_SYNC_INVOKED_AS:-$0}")" >&2
            return 3
        fi
    else
        printf '%sERROR:%s Administrator privileges required (sudo not found).\n' "$C_RED" "$C_RESET" >&2
        return 3
    fi
}

usage() {
    cat <<EOF
Usage: $(basename "${HTTPS_TIME_SYNC_INVOKED_AS:-$0}") [COMMAND] [OPTIONS]

All-in-one CLI manager for https-time-sync (v${BUNDLED_VERSION}).
Run with no arguments to open the interactive menu.

Commands:
  install [OPTS]     Install or update https-time-sync (forwards --timezone, --update-config,
                     --no-sync, -n/--dry-run, --with-gui, --no-gui, -y/--yes, -q/--quiet)
  update  [OPTS]     Alias for install
  sync    [OPTS]     Force an immediate clock sync (forwards -v/--verbose, -q/--quiet)
  status  [OPTS]     Show clock, NTP, boot stamp, service, and hook status (supports --json)
  check   [OPTS]     Test HTTPS endpoints without changing the clock (supports --json)
  logs               Show recent systemd journal logs
  uninstall [OPTS]   Uninstall https-time-sync (forwards --purge, -n/--dry-run, -y/--yes)
  gui [OPTS]         Launch the trilingual desktop GUI (supports --lang en|ru|hy)
  completion bash    Print Bash tab-completion script
  help [COMMAND]     Show help for the CLI manager or a command
  -V, --version      Print bundled version and exit
  -h, --help         Show this help message and exit

Global Options (accepted before or after a command):
  --no-color, --color=auto|always|never, -q/--quiet, -v/--verbose, -y/--yes, --json
EOF
}

suggest_unknown_cmd() {
    local bad="$1"
    local guess=""
    case "${bad,,}" in
        inst*|ins*)          guess="install" ;;
        upd*)                guess="update" ;;
        syn*|snc*)           guess="sync" ;;
        stat*|staus*|sttus*) guess="status" ;;
        chk*|chek*|chekc*)   guess="check" ;;
        log*)                guess="logs" ;;
        uninst*|rm*|rem*)    guess="uninstall" ;;
        comp*|bash*)         guess="completion" ;;
        hlp*|hep*)           guess="help" ;;
    esac
    printf 'https-time-sync-cli: '\''%s'\'' is not a command. See '\''--help'\''.\n' "$bad" >&2
    if [[ -n "$guess" ]]; then
        printf '\nDid you mean:\n  %s\n' "$guess" >&2
    fi
}

cmd_install() {
    local dry=false
    local a
    for a in "$@"; do
        if [[ "$a" == "--dry-run" || "$a" == "-n" || "$a" == "--help" || "$a" == "-h" ]]; then
            dry=true
        fi
    done
    if [[ "$dry" == true ]]; then
        bash "${PAYLOAD_DIR}/install.sh" "$@"
    else
        run_privileged bash "${PAYLOAD_DIR}/install.sh" "$@"
    fi
}

cmd_uninstall() {
    local unpriv=false
    local a
    for a in "$@"; do
        if [[ "$a" == "--help" || "$a" == "-h" || "$a" == "--dry-run" || "$a" == "-n" ]]; then
            unpriv=true
        fi
    done
    if [[ "$unpriv" == true ]]; then
        bash "${PAYLOAD_DIR}/uninstall.sh" "$@"
    else
        run_privileged bash "${PAYLOAD_DIR}/uninstall.sh" "$@"
    fi
}

cmd_sync() {
    run_privileged bash "$(active_bin)" --force "$@"
}

cmd_status() {
    bash "$(active_bin)" --status "$@"
}

cmd_check() {
    bash "$(active_bin)" --check "$@"
}

cmd_logs() {
    if command -v journalctl >/dev/null 2>&1; then
        journalctl -u https-time-sync.service -n 30 --no-pager || true
    else
        printf '%sWARN:%s journalctl is not available on this system.\n' "$C_YELLOW" "$C_RESET" >&2
    fi
}

cmd_change_timezone() {
    local cur_tz=""
    if command -v timedatectl >/dev/null 2>&1; then
        cur_tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    fi
    printf 'Current timezone: %s\n' "${cur_tz:-unknown}"
    printf 'Enter new timezone (e.g. Asia/Yerevan, Europe/London, UTC) or blank to cancel: '
    local new_tz=""
    read -r new_tz || return 0
    if [[ -z "$new_tz" ]]; then
        echo "Cancelled."
        return 0
    fi
    if run_privileged timedatectl set-timezone "$new_tz"; then
        printf '%sTimezone updated to %s.%s\n' "$C_GREEN" "$new_tz" "$C_RESET"
    else
        printf '%sERROR:%s Invalid timezone '\''%s'\''. Run '\''timedatectl list-timezones'\'' to see valid names.\n' "$C_RED" "$C_RESET" "$new_tz" >&2
    fi
}

pause_prompt() {
    printf '\n%sPress Enter to return to the menu...%s' "$C_DIM" "$C_RESET"
    read -r _ || true
}

interactive_menu() {
    while true; do
        local state primary_label default_choice status_line
        state="$(installed_state)"
        case "$state" in
            none)
                status_line="${C_YELLOW}Not installed${C_RESET}"
                primary_label="${C_GREEN}${C_BOLD}Install HTTPS Time Sync v${BUNDLED_VERSION}${C_RESET} ${C_DIM}(recommended)${C_RESET}"
                default_choice="1"
                ;;
            legacy)
                status_line="${C_YELLOW}Installed (legacy -> v${BUNDLED_VERSION} available)${C_RESET}"
                primary_label="${C_GREEN}${C_BOLD}Update to v${BUNDLED_VERSION}${C_RESET} ${C_DIM}(recommended; keeps settings)${C_RESET}"
                default_choice="1"
                ;;
            outdated:*)
                local old_v="${state#outdated:}"
                status_line="${C_YELLOW}Installed v${old_v} (v${BUNDLED_VERSION} available)${C_RESET}"
                primary_label="${C_GREEN}${C_BOLD}Update v${old_v} -> v${BUNDLED_VERSION}${C_RESET} ${C_DIM}(recommended; keeps settings)${C_RESET}"
                default_choice="1"
                ;;
            current:*)
                status_line="${C_GREEN}Installed & up to date (v${BUNDLED_VERSION})${C_RESET}"
                primary_label="Reinstall / Repair v${BUNDLED_VERSION}"
                default_choice="2"
                ;;
        esac

        echo ""
        echo "=================================================="
        printf '%sHTTPS Time Sync Manager (v%s)%s\n' "$C_BOLD$C_CYAN" "$BUNDLED_VERSION" "$C_RESET"
        printf 'Status: %s\n' "$status_line"
        printf 'Clock:  %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        echo "=================================================="
        printf '  1) %s\n' "$primary_label"
        printf '  2) Sync Clock Now\n'
        printf '  3) Check Status\n'
        printf '  4) Test HTTPS Endpoints (dry-run)\n'
        printf '  5) Change Timezone\n'
        printf '  6) View Service Logs\n'
        printf '  7) Uninstall\n'
        printf '  0) Exit\n'
        echo "=================================================="
        printf 'Choose an option [%s]: ' "$default_choice"

        local choice=""
        if ! read -r choice; then
            echo ""
            break
        fi
        choice="${choice:-$default_choice}"
        echo ""

        case "$choice" in
            1)
                cmd_install || true
                pause_prompt
                ;;
            2)
                cmd_sync --verbose || true
                pause_prompt
                ;;
            3)
                cmd_status || true
                pause_prompt
                ;;
            4)
                cmd_check || true
                pause_prompt
                ;;
            5)
                cmd_change_timezone || true
                pause_prompt
                ;;
            6)
                cmd_logs || true
                pause_prompt
                ;;
            7)
                printf 'Remove configuration file /etc/https-time-sync.conf too? [y/N]: '
                local purge_ans=""
                read -r purge_ans || true
                case "${purge_ans,,}" in
                    y|yes) cmd_uninstall --purge || true ;;
                    *)     cmd_uninstall || true ;;
                esac
                pause_prompt
                ;;
            0|q|Q|exit)
                break
                ;;
            *)
                printf '%sInvalid selection:%s %s\n' "$C_RED" "$C_RESET" "$choice"
                ;;
        esac
    done
}

main() {
    # Extract leading global flags (git-style: flags work before OR after the subcommand)
    local pre_flags=()
    while (( $# > 0 )); do
        case "$1" in
            --no-color)
                C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
                pre_flags+=("$1")
                shift
                ;;
            --color=*)
                if [[ "${1#*=}" == "never" ]]; then
                    C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
                fi
                pre_flags+=("$1")
                shift
                ;;
            --color)
                if (( $# < 2 )); then
                    printf '%sERROR:%s --color requires a value (auto|always|never).\n' "$C_RED" "$C_RESET" >&2
                    return 2
                fi
                if [[ "$2" == "never" ]]; then
                    C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
                fi
                pre_flags+=("$1" "$2")
                shift 2
                ;;
            -q|--quiet|-v|--verbose|-y|--yes|--json)
                pre_flags+=("$1")
                shift
                ;;
            *)
                break
                ;;
        esac
    done

    if (( $# == 0 )); then
        if [[ -t 0 && -t 1 ]]; then
            interactive_menu
        else
            usage
        fi
        return 0
    fi

    local subcmd="$1"
    shift
    case "$subcmd" in
        install|--install|update|--update)
            cmd_install ${pre_flags[@]+"${pre_flags[@]}"} "$@"
            ;;
        sync|--sync)
            cmd_sync ${pre_flags[@]+"${pre_flags[@]}"} "$@"
            ;;
        status|--status)
            cmd_status ${pre_flags[@]+"${pre_flags[@]}"} "$@"
            ;;
        check|--check|dry-run|--dry-run)
            cmd_check ${pre_flags[@]+"${pre_flags[@]}"} "$@"
            ;;
        logs|--logs)
            cmd_logs
            ;;
        uninstall|--uninstall)
            cmd_uninstall ${pre_flags[@]+"${pre_flags[@]}"} "$@"
            ;;
        gui|--gui)
            if command -v python3 >/dev/null 2>&1; then
                HTTPS_TIME_SYNC_PAYLOAD_DIR="$PAYLOAD_DIR" python3 -B "${PAYLOAD_DIR}/gui/https-time-sync-gui.py" "$@"
            else
                printf '%sERROR:%s python3 is required to launch the desktop GUI.\n' "$C_RED" "$C_RESET" >&2
                return 1
            fi
            ;;
        completion)
            bash "$(active_bin)" completion "${1:-bash}"
            ;;
        --version|-V|version)
            printf 'https-time-sync-cli %s\n' "$BUNDLED_VERSION"
            ;;
        --help|-h|help)
            if (( $# > 0 )); then
                case "$1" in
                    install|update) bash "${PAYLOAD_DIR}/install.sh" --help ;;
                    uninstall)      bash "${PAYLOAD_DIR}/uninstall.sh" --help ;;
                    sync|status|check|completion) bash "$(active_bin)" help "$1" ;;
                    *)              usage ;;
                esac
            else
                usage
            fi
            ;;
        *)
            suggest_unknown_cmd "$subcmd"
            return 2
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
