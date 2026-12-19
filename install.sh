#!/usr/bin/env bash
# Idempotent installer and updater for https-time-sync (zero-idle edition).
# Safe to run across multiple Raspberry Pis / Linux computers and safe to upgrade over older versions.
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

ORIG_ARGS=("$@")
CLI_TIMEZONE=""
NO_SYNC=false
DRY_RUN=false
ASSUME_YES=false
QUIET=false
UPDATE_CONFIG=false
GUI_MODE="auto"
ROOT_PREFIX="${HTTPS_TIME_SYNC_ROOT:-}"

# TTY-aware terminal colors (disabled in pipes or when NO_COLOR is set)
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

usage() {
    cat <<'EOF'
Usage: sudo bash install.sh [OPTIONS]

Idempotent installer and updater for https-time-sync (zero-idle edition).
Automatically detects existing installations, strips Windows CRLF endings,
and logs whether each file is installed, updated, or already up to date.

Options:
      --timezone TZ     Set system timezone during installation/update (overrides config TIMEZONE)
      --update-config   Replace existing /etc/https-time-sync.conf with package version
                        (backs up previous config to /etc/https-time-sync.conf.bak first)
      --with-gui        Install desktop GUI manager and Start Menu launcher
      --no-gui          Skip installing desktop GUI manager (CLI/service only)
      --no-sync         Skip immediate clock sync after installation/update
  -y, --yes             Non-interactive mode (standard automation flag)
  -q, --quiet           Minimal output
      --no-color        Disable ANSI colors (also respects NO_COLOR)
  -n, --dry-run         Preview actions without modifying any files or system settings
  -h, --help            Show this help message and exit
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --timezone)
            if (( $# < 2 )); then
                printf '%sERROR:%s --timezone requires an argument.\n' "$C_RED" "$C_RESET" >&2
                exit 2
            fi
            shift
            CLI_TIMEZONE="$1"
            ;;
        --timezone=*)
            CLI_TIMEZONE="${1#*=}"
            ;;
        --update-config)
            UPDATE_CONFIG=true
            ;;
        --with-gui)
            GUI_MODE="yes"
            ;;
        --no-gui)
            GUI_MODE="no"
            ;;
        --no-sync)
            NO_SYNC=true
            ;;
        --yes|-y)
            ASSUME_YES=true
            ;;
        --quiet|-q)
            QUIET=true
            ;;
        --no-color)
            C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
            ;;
        --color=*)
            if [[ "${1#*=}" == "never" ]]; then
                C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
            fi
            ;;
        --color)
            shift
            if [[ "${1:-}" == "never" ]]; then
                C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""; C_DIM=""; C_RESET=""
            fi
            ;;
        --dry-run|-n)
            DRY_RUN=true
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            printf '%sERROR:%s Unknown option: %s (try --help)\n' "$C_RED" "$C_RESET" "$1" >&2
            exit 2
            ;;
    esac
    shift
done

if [[ "$DRY_RUN" == false && -z "$ROOT_PREFIX" && "${EUID}" -ne 0 ]]; then
    sudo_hint="sudo bash $0"
    for _a in ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}; do
        sudo_hint+=" $(printf '%q' "$_a")"
    done
    printf '%sERROR:%s Administrator privileges required to install system service & hooks.\n' "$C_RED" "$C_RESET" >&2
    printf '  Fix: %s\n' "$sudo_hint" >&2
    printf '  Tip: Add -n (--dry-run) to preview safely without sudo.\n' >&2
    if [[ -t 0 && -t 1 && "$ASSUME_YES" == false && "$QUIET" == false ]] && command -v sudo >/dev/null 2>&1; then
        _ans=""
        printf 'Re-run with sudo now? [Y/n]: ' >&2
        if read -r _ans; then
            case "${_ans,,}" in
                ""|y|yes) exec sudo bash "$0" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"} ;;
            esac
        fi
    fi
    exit 3
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for cmd in curl systemctl date install tr mktemp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        if [[ "$cmd" == "curl" ]]; then
            printf '%sERROR:%s Required command '\''curl'\'' is missing. Install it with: sudo apt update && sudo apt install -y curl\n' "$C_RED" "$C_RESET" >&2
        else
            printf '%sERROR:%s Required command '\''%s'\'' is missing. Install it first.\n' "$C_RED" "$C_RESET" "$cmd" >&2
        fi
        exit 1
    fi
done

TMP_STAGE="$(mktemp)"
TMP_MIGRATED="$(mktemp)"
trap 'rm -f "$TMP_STAGE" "$TMP_MIGRATED"' EXIT

extract_script_version() {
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

list_config_keys() {
    local cfg="$1"
    local line key
    if [[ ! -r "$cfg" ]]; then
        return 0
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        if [[ -z "$line" || "$line" == \#* || "$line" != *=* ]]; then
            continue
        fi
        key="${line%%=*}"
        key="${key%"${key##*[![:space:]]}"}"
        if [[ -n "$key" ]]; then
            printf '%s\n' "$key"
        fi
    done < "$cfg"
}

NEW_VERSION="$(extract_script_version "${SCRIPT_DIR}/bin/https-time-sync")"
NEW_VERSION_LABEL="${NEW_VERSION:+v${NEW_VERSION}}"

# Detect whether this is a fresh install or an update of an existing installation
IS_UPDATE=false
OLD_VERSION=""
if [[ -f "${ROOT_PREFIX}/usr/local/bin/https-time-sync" \
   || -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.service" \
   || -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer" \
   || -f "${ROOT_PREFIX}/etc/cron.d/https-time" \
   || -f "${ROOT_PREFIX}/etc/https-time-sync.conf" ]]; then
    IS_UPDATE=true
    if [[ -f "${ROOT_PREFIX}/usr/local/bin/https-time-sync" ]]; then
        OLD_VERSION="$(extract_script_version "${ROOT_PREFIX}/usr/local/bin/https-time-sync")"
    fi
fi

VERSION_SUMMARY="${NEW_VERSION_LABEL:-current}"
if [[ "$IS_UPDATE" == true ]]; then
    ACTION_VERB="Updating"
    ACTION_NOUN="Update"
    if [[ -z "$OLD_VERSION" ]]; then
        VERSION_SUMMARY="legacy -> ${NEW_VERSION_LABEL:-current}"
    elif [[ "$OLD_VERSION" != "$NEW_VERSION" ]]; then
        VERSION_SUMMARY="v${OLD_VERSION} -> ${NEW_VERSION_LABEL}"
    else
        VERSION_SUMMARY="${NEW_VERSION_LABEL}"
    fi
else
    ACTION_VERB="Installing"
    ACTION_NOUN="Installation"
fi

DRY_PREFIX=""
if [[ "$DRY_RUN" == true ]]; then
    DRY_PREFIX="[DRY-RUN] "
fi

if [[ "$IS_UPDATE" == true ]]; then
    printf '%s==> %sExisting https-time-sync installation detected; updating (%s)...%s\n' \
        "$C_BOLD" "$DRY_PREFIX" "$VERSION_SUMMARY" "$C_RESET"
else
    printf '%s==> %sPerforming fresh installation of https-time-sync %s...%s\n' \
        "$C_BOLD" "$DRY_PREFIX" "$VERSION_SUMMARY" "$C_RESET"
fi

# Install or update a text file while stripping any Windows CR (\r) characters (FAT32 USB safety)
install_lf_file() {
    local mode="$1"
    local src="$2"
    local dst="$3"
    local existed=false
    local changed=true

    tr -d '\r' < "$src" > "$TMP_STAGE"
    if [[ -f "$dst" ]]; then
        existed=true
        if command -v cmp >/dev/null 2>&1 && cmp -s "$TMP_STAGE" "$dst"; then
            changed=false
        fi
    fi

    if [[ "$DRY_RUN" == true ]]; then
        if [[ "$existed" == false ]]; then
            printf '    %sWould install:%s %s\n' "$C_GREEN" "$C_RESET" "$dst"
        elif [[ "$changed" == true ]]; then
            printf '    %sWould update:%s  %s\n' "$C_CYAN" "$C_RESET" "$dst"
        else
            printf '    %sUp to date:%s    %s\n' "$C_DIM" "$C_RESET" "$dst"
        fi
        return 0
    fi

    install -d "$(dirname "$dst")"
    install -m "$mode" "$TMP_STAGE" "$dst"

    if [[ "$existed" == false ]]; then
        printf '    %sInstalled:%s  %s\n' "$C_GREEN" "$C_RESET" "$dst"
    elif [[ "$changed" == true ]]; then
        printf '    %sUpdated:%s    %s\n' "$C_CYAN" "$C_RESET" "$dst"
    else
        printf '    %sUp to date:%s %s\n' "$C_DIM" "$C_RESET" "$dst"
    fi
}

file_action_verb() {
    if [[ -f "$1" ]]; then
        printf 'Updating'
    else
        printf 'Installing'
    fi
}

# Safely read a single KEY=VALUE entry from config without executing arbitrary shell code
read_config_key() {
    local cfg="$1"
    local target_key="$2"
    local result=""
    local line key val

    if [[ ! -r "$cfg" ]]; then
        printf '%s' ""
        return 0
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        if [[ -z "$line" || "$line" == \#* || "$line" != *=* ]]; then
            continue
        fi
        key="${line%%=*}"
        val="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"
        if [[ "$key" != "$target_key" ]]; then
            continue
        fi
        if [[ "$val" =~ ^\"(.*)\"$ ]]; then
            val="${BASH_REMATCH[1]}"
        elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
            val="${BASH_REMATCH[1]}"
        else
            val="${val%%#*}"
            val="${val%"${val##*[![:space:]]}"}"
        fi
        result="$val"
    done < "$cfg"

    printf '%s' "$result"
}

detect_current_timezone() {
    local tz=""
    if command -v timedatectl >/dev/null 2>&1; then
        tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    fi
    if [[ -z "$tz" && -r "${ROOT_PREFIX}/etc/timezone" ]]; then
        tz="$(tr -d '\r\n' < "${ROOT_PREFIX}/etc/timezone" 2>/dev/null || true)"
    fi
    printf '%s' "$tz"
}

# Populate OLD_VALS / OLD_PRESENT associative arrays from an existing config (CRLF-safe, no code execution)
declare -A OLD_VALS=()
declare -A OLD_PRESENT=()
LEGACY_KEYS_FOUND=()

parse_existing_config() {
    local cfg="$1"
    local line key val
    OLD_VALS=()
    OLD_PRESENT=()
    LEGACY_KEYS_FOUND=()

    if [[ ! -r "$cfg" ]]; then
        return 0
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        if [[ -z "$line" || "$line" == \#* || "$line" != *=* ]]; then
            continue
        fi
        key="${line%%=*}"
        val="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"

        if [[ "$val" =~ ^\"(.*)\"$ ]]; then
            val="${BASH_REMATCH[1]}"
        elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
            val="${BASH_REMATCH[1]}"
        else
            val="${val%%#*}"
            val="${val%"${val##*[![:space:]]}"}"
        fi

        if [[ -n "$key" ]]; then
            OLD_PRESENT["$key"]=1
            OLD_VALS["$key"]="$val"
            case "$key" in
                RESYNC_INTERVAL_SEC) LEGACY_KEYS_FOUND+=("$key") ;;
            esac
        fi
    done < "$cfg"
}

# Render a migrated config from template_src while preserving existing user values
render_migrated_config() {
    local template_src="$1"
    local out_file="$2"
    local upgrade_old_endpoints="$3"
    local line trimmed key rhs val

    : > "$out_file"
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        trimmed="${line#"${line%%[![:space:]]*}"}"

        if [[ -z "$trimmed" || "$trimmed" == \#* || "$trimmed" != *=* ]]; then
            printf '%s\n' "$line" >> "$out_file"
            continue
        fi

        key="${trimmed%%=*}"
        rhs="${trimmed#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        rhs="${rhs#"${rhs%%[![:space:]]*}"}"

        if [[ "$key" == "ENDPOINTS" && "$upgrade_old_endpoints" == true ]]; then
            printf '%s\n' "$line" >> "$out_file"
        elif [[ -n "${OLD_PRESENT[$key]:-}" ]]; then
            val="${OLD_VALS[$key]}"
            if [[ "$rhs" == \"* ]]; then
                printf '%s="%s"\n' "$key" "$val" >> "$out_file"
            elif [[ "$rhs" == \'* ]]; then
                printf "%s='%s'\n" "$key" "$val" >> "$out_file"
            else
                printf '%s=%s\n' "$key" "$val" >> "$out_file"
            fi
        else
            printf '%s\n' "$line" >> "$out_file"
        fi
    done < "$template_src"
}

join_csv() {
    local out="" item
    for item in "$@"; do
        if [[ -z "$out" ]]; then
            out="$item"
        else
            out="${out}, ${item}"
        fi
    done
    printf '%s' "$out"
}

readonly OLD_DEFAULT_ENDPOINTS="https://www.google.com https://cloudflare.com https://deb.debian.org https://1.1.1.1"

CONF_SRC="${SCRIPT_DIR}/etc/https-time-sync.conf"
CONF_DST="${ROOT_PREFIX}/etc/https-time-sync.conf"
CONF_EXAMPLE="${ROOT_PREFIX}/usr/local/share/doc/https-time-sync/https-time-sync.conf.example"

if [[ ! -f "$CONF_DST" ]]; then
    echo "==> Installing configuration..."
    install_lf_file 0644 "$CONF_SRC" "$CONF_DST"
elif [[ "$UPDATE_CONFIG" == true ]]; then
    echo "==> Updating configuration (--update-config)..."
    tr -d '\r' < "$CONF_SRC" > "$TMP_STAGE"
    if command -v cmp >/dev/null 2>&1 && cmp -s "$TMP_STAGE" "$CONF_DST"; then
        printf '    %sUp to date:%s %s\n' "$C_DIM" "$C_RESET" "$CONF_DST"
    else
        if [[ "$DRY_RUN" == true ]]; then
            printf '    %sWould back up:%s %s.bak\n' "$C_YELLOW" "$C_RESET" "$CONF_DST"
            printf '    %sWould update:%s  %s\n' "$C_CYAN" "$C_RESET" "$CONF_DST"
        else
            install -m 0644 "$CONF_DST" "${CONF_DST}.bak"
            printf '    %sBacked up:%s  %s.bak\n' "$C_YELLOW" "$C_RESET" "$CONF_DST"
            install_lf_file 0644 "$CONF_SRC" "$CONF_DST"
        fi
    fi
else
    parse_existing_config "$CONF_DST"

    missing_keys=()
    while IFS= read -r k; do
        [[ -z "$k" ]] && continue
        if [[ -z "${OLD_PRESENT[$k]:-}" ]]; then
            missing_keys+=("$k")
        fi
    done < <(list_config_keys "$CONF_SRC")

    upgrade_old_endpoints=false
    if [[ "${OLD_VALS[ENDPOINTS]:-}" == "$OLD_DEFAULT_ENDPOINTS" ]]; then
        upgrade_old_endpoints=true
    fi

    has_crlf=false
    if LC_ALL=C grep -q $'\r' "$CONF_DST" 2>/dev/null; then
        has_crlf=true
    fi

    if (( ${#missing_keys[@]} > 0 || ${#LEGACY_KEYS_FOUND[@]} > 0 )) || [[ "$upgrade_old_endpoints" == true || "$has_crlf" == true ]]; then
        echo "==> Migrating configuration (preserving existing settings)..."
        render_migrated_config "$CONF_SRC" "$TMP_MIGRATED" "$upgrade_old_endpoints"

        if [[ "$DRY_RUN" == true ]]; then
            printf '    %sWould back up:%s %s.bak\n' "$C_YELLOW" "$C_RESET" "$CONF_DST"
            printf '    %sWould migrate:%s %s\n' "$C_CYAN" "$C_RESET" "$CONF_DST"
        else
            install -m 0644 "$CONF_DST" "${CONF_DST}.bak"
            printf '    %sBacked up:%s  %s.bak\n' "$C_YELLOW" "$C_RESET" "$CONF_DST"
            install -m 0644 "$TMP_MIGRATED" "$CONF_DST"
            printf '    %sMigrated:%s   %s\n' "$C_CYAN" "$C_RESET" "$CONF_DST"
        fi

        if (( ${#missing_keys[@]} > 0 )); then
            printf '      + Added new options: %s\n' "$(join_csv "${missing_keys[@]}")"
        fi
        if (( ${#LEGACY_KEYS_FOUND[@]} > 0 )); then
            printf '      - Removed legacy options: %s\n' "$(join_csv "${LEGACY_KEYS_FOUND[@]}")"
        fi
        if [[ "$upgrade_old_endpoints" == true ]]; then
            printf '      ~ Upgraded default ENDPOINTS (replaced duplicate cloudflare.com with apple.com)\n'
        fi
        if [[ "$has_crlf" == true ]]; then
            printf '      ~ Normalized Windows CRLF line endings to LF\n'
        fi
        if [[ -n "${OLD_VALS[TIMEZONE]:-}" ]]; then
            printf '      = Preserved existing settings (TIMEZONE="%s")\n' "${OLD_VALS[TIMEZONE]}"
        else
            printf '      = Preserved existing custom settings\n'
        fi
    else
        echo "==> Checking configuration..."
        printf '    %sUp to date:%s %s (keeping existing settings)\n' "$C_DIM" "$C_RESET" "$CONF_DST"
    fi
fi

# Read effective TIMEZONE (from installed config, or source template during fresh dry-run)
if [[ -r "$CONF_DST" && "$UPDATE_CONFIG" == false ]]; then
    TIMEZONE="$(read_config_key "$CONF_DST" TIMEZONE)"
else
    TIMEZONE="$(read_config_key "$CONF_SRC" TIMEZONE)"
fi
if [[ -n "$CLI_TIMEZONE" ]]; then
    TIMEZONE="$CLI_TIMEZONE"
fi

echo "==> ${ACTION_VERB} sync script and documentation..."
install_lf_file 0755 "${SCRIPT_DIR}/bin/https-time-sync" "${ROOT_PREFIX}/usr/local/bin/https-time-sync"
install_lf_file 0644 "${SCRIPT_DIR}/README.md" "${ROOT_PREFIX}/usr/local/share/doc/https-time-sync/README.md"
install_lf_file 0644 "$CONF_SRC" "$CONF_EXAMPLE"
if [[ -f "${SCRIPT_DIR}/uninstall.sh" ]]; then
    install_lf_file 0755 "${SCRIPT_DIR}/uninstall.sh" "${ROOT_PREFIX}/usr/local/share/https-time-sync/uninstall.sh"
fi

# Desktop GUI & Start Menu launcher (auto-installed on desktop systems unless --no-gui)
INSTALL_GUI=false
if [[ -f "${SCRIPT_DIR}/gui/https-time-sync-gui.py" && -f "${SCRIPT_DIR}/desktop/https-time-sync.desktop" ]]; then
    if [[ "$GUI_MODE" == "yes" ]]; then
        INSTALL_GUI=true
    elif [[ "$GUI_MODE" == "auto" ]]; then
        if [[ -d "${ROOT_PREFIX}/usr/share/applications" ]] && command -v python3 >/dev/null 2>&1; then
            INSTALL_GUI=true
        fi
    fi
fi

GUI_SUMMARY="not installed (headless / CLI only)"
if [[ "$INSTALL_GUI" == true ]]; then
    GUI_DST="${ROOT_PREFIX}/usr/local/bin/https-time-sync-gui"
    DESKTOP_DST="${ROOT_PREFIX}/usr/local/share/applications/https-time-sync.desktop"
    echo "==> $(file_action_verb "$GUI_DST") desktop GUI manager and Start Menu launcher..."
    install_lf_file 0755 "${SCRIPT_DIR}/gui/https-time-sync-gui.py" "$GUI_DST"
    install_lf_file 0644 "${SCRIPT_DIR}/desktop/https-time-sync.desktop" "$DESKTOP_DST"
    if [[ "$DRY_RUN" == false && -z "$ROOT_PREFIX" ]] && command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database /usr/local/share/applications >/dev/null 2>&1 || true
    fi
    GUI_SUMMARY="installed (Applications -> System/Preferences -> HTTPS Time Sync)"
fi

if [[ -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer" || -f "${ROOT_PREFIX}/etc/cron.d/https-time" ]]; then
    echo "==> Cleaning up legacy timer or cron jobs..."
    if [[ -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer" ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            printf '    %sWould remove legacy:%s %s\n' "$C_YELLOW" "$C_RESET" "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer"
        else
            systemctl disable --now https-time-sync.timer 2>/dev/null || true
            rm -f "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer"
            printf '    %sRemoved legacy:%s %s\n' "$C_YELLOW" "$C_RESET" "${ROOT_PREFIX}/etc/systemd/system/https-time-sync.timer"
        fi
    fi
    if [[ -f "${ROOT_PREFIX}/etc/cron.d/https-time" ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            printf '    %sWould remove legacy:%s %s\n' "$C_YELLOW" "$C_RESET" "${ROOT_PREFIX}/etc/cron.d/https-time"
        else
            rm -f "${ROOT_PREFIX}/etc/cron.d/https-time"
            printf '    %sRemoved legacy:%s %s\n' "$C_YELLOW" "$C_RESET" "${ROOT_PREFIX}/etc/cron.d/https-time"
        fi
    fi
fi

SERVICE_DST="${ROOT_PREFIX}/etc/systemd/system/https-time-sync.service"
echo "==> $(file_action_verb "$SERVICE_DST") zero-idle systemd boot service..."
install_lf_file 0644 "${SCRIPT_DIR}/systemd/https-time-sync.service" "$SERVICE_DST"

if [[ -d "${ROOT_PREFIX}/etc/bash_completion.d" ]]; then
    COMP_TMP="$(mktemp)"
    bash "${SCRIPT_DIR}/bin/https-time-sync" completion bash > "$COMP_TMP"
    COMP_DST="${ROOT_PREFIX}/etc/bash_completion.d/https-time-sync"
    echo "==> $(file_action_verb "$COMP_DST") Bash tab completion..."
    install_lf_file 0644 "$COMP_TMP" "$COMP_DST"
    rm -f "$COMP_TMP"
fi

INSTALLED_HOOKS=()
if [[ -d "${ROOT_PREFIX}/etc/NetworkManager/dispatcher.d" ]]; then
    NM_DST="${ROOT_PREFIX}/etc/NetworkManager/dispatcher.d/90-https-time-sync"
    echo "==> $(file_action_verb "$NM_DST") NetworkManager instant-sync hook..."
    install_lf_file 0755 "${SCRIPT_DIR}/hooks/90-https-time-sync-nm" "$NM_DST"
    INSTALLED_HOOKS+=("NetworkManager")
fi

if [[ -d "${ROOT_PREFIX}/lib/dhcpcd/dhcpcd-hooks" ]]; then
    DHCPCD_DST="${ROOT_PREFIX}/lib/dhcpcd/dhcpcd-hooks/90-https-time-sync"
    echo "==> $(file_action_verb "$DHCPCD_DST") dhcpcd instant-sync hook..."
    install_lf_file 0644 "${SCRIPT_DIR}/hooks/90-https-time-sync-dhcpcd" "$DHCPCD_DST"
    INSTALLED_HOOKS+=("dhcpcd")
elif [[ -d "${ROOT_PREFIX}/usr/lib/dhcpcd/dhcpcd-hooks" ]]; then
    DHCPCD_DST="${ROOT_PREFIX}/usr/lib/dhcpcd/dhcpcd-hooks/90-https-time-sync"
    echo "==> $(file_action_verb "$DHCPCD_DST") dhcpcd instant-sync hook..."
    install_lf_file 0644 "${SCRIPT_DIR}/hooks/90-https-time-sync-dhcpcd" "$DHCPCD_DST"
    INSTALLED_HOOKS+=("dhcpcd")
fi

if [[ -d "${ROOT_PREFIX}/etc/networkd-dispatcher/routable.d" ]]; then
    NETD_DST="${ROOT_PREFIX}/etc/networkd-dispatcher/routable.d/90-https-time-sync"
    echo "==> $(file_action_verb "$NETD_DST") networkd-dispatcher instant-sync hook..."
    install_lf_file 0755 "${SCRIPT_DIR}/hooks/90-https-time-sync-networkd" "$NETD_DST"
    INSTALLED_HOOKS+=("networkd-dispatcher")
fi

HOOKS_SUMMARY="none (boot service backoff only)"
if (( ${#INSTALLED_HOOKS[@]} > 0 )); then
    HOOKS_SUMMARY="${INSTALLED_HOOKS[0]}"
    for h in "${INSTALLED_HOOKS[@]:1}"; do
        HOOKS_SUMMARY="${HOOKS_SUMMARY}, ${h}"
    done
else
    echo "==> Network hooks: none detected (boot service backoff will still sync automatically)."
fi

CURRENT_TZ="$(detect_current_timezone)"
FINAL_TZ="${CURRENT_TZ:-unchanged}"

if command -v timedatectl >/dev/null 2>&1; then
    if [[ -n "$TIMEZONE" ]]; then
        echo "==> Configuring timezone (${TIMEZONE}) and keeping native NTP enabled..."
        if [[ "$DRY_RUN" == true ]]; then
            printf '    Would set timezone: %s (current: %s)\n' "$TIMEZONE" "${CURRENT_TZ:-unknown}"
            FINAL_TZ="${TIMEZONE} (dry-run)"
        else
            if timedatectl set-timezone "$TIMEZONE" 2>/dev/null; then
                FINAL_TZ="$TIMEZONE"
            else
                printf '    %sWARN:%s Failed to set timezone '\''%s'\''. Check valid names with: timedatectl list-timezones\n' \
                    "$C_YELLOW" "$C_RESET" "$TIMEZONE" >&2
                FINAL_TZ="${CURRENT_TZ:-unknown} (set-timezone failed)"
            fi
        fi
    else
        echo "==> Keeping existing system timezone (${FINAL_TZ}) and native NTP enabled..."
    fi
    if [[ "$DRY_RUN" == false ]]; then
        timedatectl set-ntp true || true
    fi
fi

if [[ "$DRY_RUN" == true ]]; then
    echo ""
    echo "========================================"
    printf '%sDry-run complete!%s No files or system settings were modified.\n' "$C_BOLD" "$C_RESET"
    printf '  Planned action: %s (%s)\n' "$ACTION_NOUN" "$VERSION_SUMMARY"
    printf '  Timezone:       %s\n' "$FINAL_TZ"
    printf '  Hooks:          %s\n' "$HOOKS_SUMMARY"
    echo "========================================"
    exit 0
fi

if [[ "$IS_UPDATE" == true ]]; then
    echo "==> Reloading and ensuring boot service is enabled..."
else
    echo "==> Enabling boot service (runs once per boot, then stops completely)..."
fi
systemctl daemon-reload
systemctl enable https-time-sync.service
# Stop any previous waiting instance before running immediate sync
systemctl stop https-time-sync.service 2>/dev/null || true

SERVICE_SUMMARY="enabled (will run on next boot)"
CLOCK_SUMMARY="$(date '+%Y-%m-%d %H:%M:%S %Z')"

if [[ "$NO_SYNC" == true ]]; then
    SYNC_HEADER="${ACTION_NOUN} complete! (--no-sync specified; ${VERSION_SUMMARY})"
else
    echo "==> Running immediate clock sync..."
    BEFORE_TIME="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    BEFORE_EPOCH="$(LC_ALL=C date -u +%s)"

    if "${ROOT_PREFIX}/usr/local/bin/https-time-sync" --force; then
        AFTER_TIME="$(date '+%Y-%m-%d %H:%M:%S %Z')"
        AFTER_EPOCH="$(LC_ALL=C date -u +%s)"
        EPOCH_DIFF=$(( AFTER_EPOCH - BEFORE_EPOCH ))
        (( EPOCH_DIFF < 0 )) && EPOCH_DIFF=$(( -EPOCH_DIFF ))
        if (( EPOCH_DIFF > 2 )); then
            CLOCK_SUMMARY="${BEFORE_TIME} -> ${AFTER_TIME}"
        else
            CLOCK_SUMMARY="${AFTER_TIME} (already accurate)"
        fi
        SERVICE_SUMMARY="enabled, idle (synced this boot)"
        SYNC_HEADER="${ACTION_NOUN} complete! (${VERSION_SUMMARY})"
    else
        CLOCK_SUMMARY="$(date '+%Y-%m-%d %H:%M:%S %Z') (offline — waiting for internet)"
        SERVICE_SUMMARY="enabled, active (waiting silently in background)"
        SYNC_HEADER="${ACTION_NOUN} complete! Currently offline (${VERSION_SUMMARY})"
        systemctl start --no-block https-time-sync.service || true
    fi
fi

echo ""
echo "========================================"
printf '%s%s%s\n' "$C_GREEN$C_BOLD" "$SYNC_HEADER" "$C_RESET"
printf '  Clock:    %s\n' "$CLOCK_SUMMARY"
printf '  Timezone: %s\n' "$FINAL_TZ"
printf '  Hooks:    %s\n' "$HOOKS_SUMMARY"
printf '  GUI App:  %s\n' "$GUI_SUMMARY"
printf '  Service:  %s\n' "$SERVICE_SUMMARY"
echo ""
echo "Useful commands:"
echo "  https-time-sync status          Check clock, NTP, and service status (--json supported)"
echo "  https-time-sync check           Test HTTPS endpoints without changing clock"
echo "  sudo https-time-sync sync -f    Force an immediate sync"
echo "  journalctl -u https-time-sync.service -n 20"
echo "========================================"
