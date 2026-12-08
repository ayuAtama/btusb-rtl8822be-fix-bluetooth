#!/bin/bash
#
# install-bt-watchdog.sh - install the RTL8822BE Bluetooth recovery watchdog.
#
# Installs:
#   /usr/local/sbin/recover-bt
#   /usr/local/sbin/bt-watchdog
#   /etc/systemd/system/bt-watchdog.service
#   /etc/systemd/system/bt-watchdog.timer
#
# The timer checks every 30s after the first two minutes of uptime. Recovery
# only runs when the Bluetooth USB device is missing or its HCI address is
# invalid, with a five-minute cooldown between attempts.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
msg() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }

command -v systemctl >/dev/null 2>&1 || {
    echo "systemd is required for the watchdog" >&2
    exit 1
}

msg "Installing recovery scripts"
install -Dm755 "${SCRIPT_DIR}/recover-bt.sh" /usr/local/sbin/recover-bt
install -Dm755 "${SCRIPT_DIR}/bt-watchdog.sh" /usr/local/sbin/bt-watchdog

msg "Installing systemd units"
install -Dm644 "${SCRIPT_DIR}/bt-watchdog.service" /etc/systemd/system/bt-watchdog.service
install -Dm644 "${SCRIPT_DIR}/bt-watchdog.timer" /etc/systemd/system/bt-watchdog.timer

systemctl daemon-reload
systemctl enable --now bt-watchdog.timer

msg "Watchdog installed and timer started"
systemctl --no-pager --full status bt-watchdog.timer || true

echo
msg "Current health check"
/usr/local/sbin/bt-watchdog --check || true

echo
msg "Inspect recovery activity with: journalctl -u bt-watchdog.service -b"
