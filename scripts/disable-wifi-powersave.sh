#!/bin/bash
#
# disable-wifi-powersave.sh - disable NetworkManager and driver Wi-Fi power
# saving on the RTL8822BE combo card.
#
# On some kernels rtw88 logs "firmware failed to leave lps state" and the
# Bluetooth half then resets. This keeps the Wi-Fi half awake and is a
# mitigation, not a complete fix.
#
# Run as root. Wi-Fi may disconnect briefly while NetworkManager restarts.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }

msg()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*"; }

NM_CONF=/etc/NetworkManager/conf.d/99-bluetooth-stability.conf

msg "Disabling NetworkManager Wi-Fi powersave"
printf '%s\n' \
    '# Managed by btusb-rtl8822be-fix disable-wifi-powersave.sh' \
    '[connection]' \
    'wifi.powersave=2' \
    > "$NM_CONF"

if systemctl is-active --quiet NetworkManager; then
    systemctl restart NetworkManager
else
    warn "NetworkManager is not active; config will apply the next time it starts"
fi

WIFI_IF=""
for uevent in /sys/class/net/*/device/uevent; do
    [ -r "$uevent" ] || continue
    if grep -q '^DRIVER=rtw88' "$uevent" 2>/dev/null; then
        WIFI_IF="$(basename "$(dirname "$(dirname "$uevent")")")"
        break
    fi
done

if [ -n "$WIFI_IF" ] && command -v iw >/dev/null 2>&1; then
    msg "Disabling runtime powersave on ${WIFI_IF}"
    iw dev "$WIFI_IF" set power_save off 2>/dev/null || warn "iw could not disable powersave on ${WIFI_IF}"
else
    warn "could not find rtw88 netdev or 'iw' is not installed"
fi

msg "Current NetworkManager powersave settings"
grep -R '^wifi.powersave' /etc/NetworkManager/conf.d/ /etc/NetworkManager/NetworkManager.conf 2>/dev/null || true
