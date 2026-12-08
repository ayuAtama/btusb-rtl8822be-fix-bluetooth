#!/bin/bash
#
# bt-watchdog.sh - detect a wedged RTL8822BE Bluetooth controller and trigger
# recover-bt.sh automatically.
#
# Install with scripts/install-bt-watchdog.sh, which runs this from a systemd
# timer every 30 seconds. A normal, intentionally powered-off controller is
# considered healthy as long as its HCI device still has a real BD address.
#
# Usage:
#   sudo bt-watchdog              # check and recover if needed
#   bt-watchdog --check           # report health only, no recovery
set -uo pipefail

BT_VENDOR="${BT_WATCHDOG_VENDOR:-13d3}"
BT_PRODUCT="${BT_WATCHDOG_PRODUCT:-3537}"
STATE_FILE=/run/bt-watchdog.last
COOLDOWN="${BT_WATCHDOG_COOLDOWN:-300}"
CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [ -n "${BT_WATCHDOG_RECOVER:-}" ]; then
    RECOVER="$BT_WATCHDOG_RECOVER"
elif [ -x "${SCRIPT_DIR}/recover-bt" ]; then
    RECOVER="${SCRIPT_DIR}/recover-bt"
else
    RECOVER="${SCRIPT_DIR}/recover-bt.sh"
fi

log() { printf '%s bt-watchdog: %s\n' "$(date -Is)" "$*"; }

if [ "$CHECK_ONLY" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    log "must run as root"
    exit 1
fi

find_bt_usb() {
    local dev
    for dev in /sys/bus/usb/devices/*; do
        [ -f "$dev/idVendor" ] || continue
        [ -f "$dev/idProduct" ] || continue
        if [ "$(cat "$dev/idVendor")" = "$BT_VENDOR" ] &&
           [ "$(cat "$dev/idProduct")" = "$BT_PRODUCT" ]; then
            basename "$dev"
            return 0
        fi
    done
    return 1
}

find_hci_for_usb() {
    local usb="$1" hci dev
    for hci in /sys/class/bluetooth/hci*; do
        [ -e "$hci" ] || continue
        dev="$(readlink -f "$hci/device" 2>/dev/null || true)"
        case "$dev" in
            */"$usb":*)
                basename "$hci"
                return 0
                ;;
        esac
    done
    return 1
}

journal_seen_bt() {
    local pattern="idVendor=${BT_VENDOR}, idProduct=${BT_PRODUCT}|${BT_VENDOR}:${BT_PRODUCT}"
    if command -v journalctl >/dev/null 2>&1; then
        journalctl -k -b --no-pager 2>/dev/null | grep -qE "$pattern"
    else
        dmesg 2>/dev/null | grep -qE "$pattern"
    fi
}

resolve_xhci() {
    local path=""
    if [ -n "$bt_usb" ]; then
        path="$(readlink -f "/sys/bus/usb/devices/${bt_usb}" 2>/dev/null || true)"
    elif [ -e /sys/bus/usb/devices/usb1 ]; then
        path="$(readlink -f /sys/bus/usb/devices/usb1 2>/dev/null || true)"
    fi
    [ -n "$path" ] && basename "${path%%/usb*}"
}

if ! systemctl is-enabled --quiet bluetooth 2>/dev/null; then
    log "bluetooth.service is not enabled; skipping"
    exit 0
fi

bt_usb="$(find_bt_usb || true)"
hci=""
reason=""

if [ -z "$bt_usb" ]; then
    if journal_seen_bt; then
        reason="Bluetooth USB ${BT_VENDOR}:${BT_PRODUCT} disappeared"
    else
        log "Bluetooth USB absent and never enumerated this boot; skipping"
        exit 0
    fi
else
    hci="$(find_hci_for_usb "$bt_usb" || true)"
    if [ -z "$hci" ]; then
        reason="Bluetooth USB ${bt_usb} is present but has no HCI device"
    else
        if command -v hciconfig >/dev/null 2>&1; then
            bd="$(timeout 5 hciconfig "$hci" 2>/dev/null |
                  awk '/BD Address:/{print $3; exit}')"
        else
            bd="$(timeout 8 bluetoothctl show 2>/dev/null |
                  awk '/^Controller /{print $2; exit}')"
        fi
        if [ -z "$bd" ] || [ "$bd" = "00:00:00:00:00:00" ]; then
            reason="HCI ${hci} has invalid BD address '${bd:-unknown}'"
        else
            log "healthy: ${hci} on ${bt_usb}, BD ${bd}"
            rm -f "$STATE_FILE" 2>/dev/null || true
            exit 0
        fi
    fi
fi

log "unhealthy: ${reason}"

if [ "$CHECK_ONLY" -eq 1 ]; then
    exit 1
fi

now="$(date +%s)"
last="$(cat "$STATE_FILE" 2>/dev/null || true)"
case "$last" in
    ''|*[!0-9]*) last=0 ;;
esac
if [ "$last" -gt 0 ] && [ $((now - last)) -lt "$COOLDOWN" ]; then
    log "recovery cooldown active ($((COOLDOWN - (now - last)))s remaining)"
    exit 0
fi

if [ ! -x "$RECOVER" ]; then
    log "recovery script is missing or not executable: $RECOVER"
    exit 1
fi

xhci="$(resolve_xhci || true)"
printf '%s\n' "$now" > "$STATE_FILE"

if [ -n "$xhci" ]; then
    log "starting recovery on xHCI ${xhci}"
    "$RECOVER" "$xhci"
else
    log "starting recovery (xHCI auto-detect)"
    "$RECOVER"
fi
rc=$?

if [ "$rc" -eq 0 ]; then
    log "recovery finished"
else
    log "recovery failed (exit ${rc})"
fi
exit "$rc"
