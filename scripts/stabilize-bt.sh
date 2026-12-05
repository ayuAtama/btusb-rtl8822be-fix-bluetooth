#!/bin/bash
#
# stabilize-bt.sh - reduce Wi-Fi/Bluetooth power-management interference on
# RTL8822BE combo systems where btusb resets after a period of idle/coexistence.
#
# This is a mitigation, not a complete fix. It:
#   * disables rtw88 deep LPS and PCIe ASPM for the Wi-Fi half
#   * disables USB autosuspend globally and for the BT/Wi-Fi PCI parents
#   * persists those settings in /etc/modprobe.d and the GRUB command line
#
# Run as root. A reboot is recommended after the first run.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }

msg()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*"; }

RTW88_CONF=/etc/modprobe.d/rtw88.conf
GRUB_FILE=/etc/default/grub

msg "Writing rtw88 power-management options"
if [ -f "$RTW88_CONF" ] && ! grep -q 'Managed by btusb-rtl8822be-fix' "$RTW88_CONF"; then
    cp -a "$RTW88_CONF" "${RTW88_CONF}.bak.$(date +%Y%m%d%H%M%S)"
    warn "existing $RTW88_CONF backed up"
fi
printf '%s\n' \
    '# Managed by btusb-rtl8822be-fix stabilize-bt.sh' \
    'options rtw88_core disable_lps_deep=Y' \
    'options rtw88_pci disable_aspm=Y' \
    > "$RTW88_CONF"

add_grub_param() {
    local param="$1"
    if ! grep -q -- "$param" "$GRUB_FILE"; then
        sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=\"\([^\"]*\)\"|GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $param\"|" "$GRUB_FILE"
    fi
}

msg "Persisting USB/PCIe power-management parameters"
add_grub_param 'usbcore.autosuspend=-1'
add_grub_param 'pcie_aspm=off'
if command -v update-grub >/dev/null 2>&1; then
    update-grub
elif command -v grub2-mkconfig >/dev/null 2>&1; then
    grub2-mkconfig -o "$(find /boot -maxdepth 1 -name 'grub.cfg' | head -1)"
else
    warn "no update-grub/grub2-mkconfig found; regenerate your bootloader config manually"
fi

msg "Applying live power-management changes"
if [ -w /sys/module/usbcore/parameters/autosuspend ]; then
    echo -n -1 > /sys/module/usbcore/parameters/autosuspend
fi

BT_DEVPATH="$(readlink -f /sys/class/bluetooth/hci0/device 2>/dev/null || true)"
# The USB bus parent (usb1) sits directly below the xHCI PCI function.
XHCI_PCI="$(basename "${BT_DEVPATH%%/usb*}" 2>/dev/null || true)"

WIFI_PCI=""
for uevent in /sys/class/net/*/device/uevent; do
    [ -r "$uevent" ] || continue
    if grep -q '^DRIVER=rtw88' "$uevent" 2>/dev/null; then
        WIFI_PCI="$(sed -n 's/^PCI_SLOT_NAME=//p' "$uevent" | head -1)"
        break
    fi
done

for pci in "$XHCI_PCI" "$WIFI_PCI"; do
    [ -n "$pci" ] || continue
    ctl="/sys/bus/pci/devices/${pci}/power/control"
    if [ -w "$ctl" ]; then
        echo off > "$ctl"
        msg "runtime PM disabled for ${pci}"
    fi
done

msg "Reloading rtw88 with new options"
modprobe -r rtw88_8822be 2>/dev/null || true
modprobe rtw88_8822be 2>/dev/null || warn "could not reload rtw88_8822be; reboot to apply"

msg "Current state"
grep 'GRUB_CMDLINE_LINUX_DEFAULT' "$GRUB_FILE" || true
cat "$RTW88_CONF"
