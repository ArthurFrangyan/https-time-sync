#!/usr/bin/env bash
# Clean uninstaller for https-time-sync.
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

ORIG_ARGS=("$@")
PURGE=false

C_BOLD=""
C_GREEN=""
C_YELLOW=""
C_RED=""
C_RESET=""

if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
    C_BOLD=$'\033[1m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
    C_RESET=$'\033[0m'
fi

usage() {
    cat <<'EOF'
Usage: sudo bash uninstall.sh [OPTIONS]

Clean uninstaller for https-time-sync.

Options:
      --purge           Also remove /etc/https-time-sync.conf (and .bak backup)
  -h, --help            Show this help message and exit
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --purge)
            PURGE=true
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

if [[ "${EUID}" -ne 0 ]]; then
    if (( ${#ORIG_ARGS[@]} > 0 )); then
        printf '%sERROR:%s Please run as root: sudo bash uninstall.sh %s\n' "$C_RED" "$C_RESET" "${ORIG_ARGS[*]}" >&2
    else
        printf '%sERROR:%s Please run as root: sudo bash uninstall.sh\n' "$C_RED" "$C_RESET" >&2
    fi
    exit 1
fi

echo "==> Stopping and disabling systemd units..."
systemctl disable --now https-time-sync.timer 2>/dev/null || true
systemctl disable --now https-time-sync.service 2>/dev/null || true

echo "==> Removing installed files..."
rm -f /etc/systemd/system/https-time-sync.service
rm -f /etc/systemd/system/https-time-sync.timer
rm -f /etc/cron.d/https-time
rm -f /etc/NetworkManager/dispatcher.d/90-https-time-sync
rm -f /lib/dhcpcd/dhcpcd-hooks/90-https-time-sync
rm -f /usr/lib/dhcpcd/dhcpcd-hooks/90-https-time-sync
rm -f /etc/networkd-dispatcher/routable.d/90-https-time-sync
rm -f /usr/local/bin/https-time-sync
rm -f /run/https-time-sync.stamp
rm -f /run/https-time-sync.lock
rm -rf /usr/local/share/doc/https-time-sync

if [[ "$PURGE" == true ]]; then
    echo "==> Purging /etc/https-time-sync.conf..."
    rm -f /etc/https-time-sync.conf /etc/https-time-sync.conf.bak
else
    printf '    %sKept%s /etc/https-time-sync.conf (run '\''sudo bash uninstall.sh --purge'\'' to remove it too).\n' "$C_YELLOW" "$C_RESET"
fi

systemctl daemon-reload
systemctl reset-failed https-time-sync.service 2>/dev/null || true
printf '%sUninstall complete.%s\n' "$C_GREEN$C_BOLD" "$C_RESET"
