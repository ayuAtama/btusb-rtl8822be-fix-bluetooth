#!/bin/bash
#
# recover-bt.sh - try to recover a wedged RTL8822BE Bluetooth controller
# without rebooting the whole machine.
#
# The BT radio sits alone on xHCI PCI function 0000:05:00.3 in the tested
# ASUS FX505DT. When its firmware hangs, btusb's USB reset is not enough: the
# chip re-enumerates but btrtl cannot talk to it ("Read reg16 failed").
# Resetting and rebinding the xHCI function reinitializes the port and forces
# a clean enumeration; this usually brings the controller back.
#
# Run as root. If the script cannot recover the adapter, reboot (a cold boot
# is best if a warm reboot does not help).
set -uo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }

msg()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*"; }

# Write a sysfs attribute without letting a stuck D-state kernel worker hang
# this script forever. The background write may remain blocked, but the script
# can continue and report the failure.
write_attr() {
    local value="$1" path="$2" seconds="${3:-15}"
    local pid i=0

    if [ ! -e "$path" ]; then
        warn "missing: $path"
        return 1
    fi

    ( printf '%s\n' "$value" > "$path" ) &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$seconds" ]; do
        sleep 1
        i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        warn "write to $path still blocked after ${seconds}s"
        return 124
    fi
    wait "$pid" 2>/dev/null
}

BT_VENDOR=13d3
BT_PRODUCT=3537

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

hci_address() {
    local hci="$1" bd=""
    if command -v hciconfig >/dev/null 2>&1; then
        bd="$(timeout 5 hciconfig "$hci" 2>/dev/null |
              awk '/BD Address:/{print $3; exit}')"
    else
        bd="$(timeout 8 bluetoothctl show 2>/dev/null |
              awk '/^Controller /{print $2; exit}')"
    fi
    printf '%s\n' "$bd"
}

bt_is_healthy() {
    local usb hci bd
    usb="$(find_bt_usb || true)"
    [ -n "$usb" ] || return 1
    hci="$(find_hci_for_usb "$usb" || true)"
    [ -n "$hci" ] || return 1
    bd="$(hci_address "$hci")"
    [ -n "$bd" ] && [ "$bd" != "00:00:00:00:00:00" ]
}

BT_USB="$(find_bt_usb || true)"

# Optional first argument: xHCI PCI address, e.g. 0000:05:00.3.
XHCI_PCI="${1:-}"
if [ -n "$XHCI_PCI" ] && [ ! -e "/sys/bus/pci/devices/${XHCI_PCI}" ]; then
    warn "xHCI PCI device ${XHCI_PCI} does not exist"
    exit 1
fi

if [ -n "$BT_USB" ]; then
    BT_PATH="$(readlink -f "/sys/bus/usb/devices/${BT_USB}")"
    detected_xhci="$(basename "${BT_PATH%%/usb*}")"
    if [ -n "$XHCI_PCI" ] && [ "$XHCI_PCI" != "$detected_xhci" ]; then
        warn "overriding detected xHCI ${detected_xhci} with ${XHCI_PCI}"
    else
        XHCI_PCI="$detected_xhci"
    fi
fi

if [ -z "$XHCI_PCI" ] && [ -e /sys/bus/usb/devices/usb1 ]; then
    root_path="$(readlink -f /sys/bus/usb/devices/usb1)"
    XHCI_PCI="$(basename "${root_path%%/usb*}")"
    warn "BT device is not enumerated; assuming USB bus 1 belongs to xHCI ${XHCI_PCI}"
fi

if [ -z "$XHCI_PCI" ]; then
    warn "cannot determine the Bluetooth xHCI controller"
    warn "rerun with the PCI address: sudo $0 0000:05:00.3"
    exit 1
fi

if [ -z "$BT_USB" ]; then
    warn "RTL8822BE Bluetooth USB device ${BT_VENDOR}:${BT_PRODUCT} is not enumerated"
    warn "will reset xHCI ${XHCI_PCI} and wait for it to reappear"
fi

msg "Found Bluetooth USB ${BT_USB:-<absent>} on xHCI ${XHCI_PCI}"

msg "Stopping Bluetooth service"
systemctl stop bluetooth 2>/dev/null || true

if [ -n "$BT_USB" ]; then
    msg "Unbinding btusb interfaces"
    for intf in /sys/bus/usb/devices/${BT_USB}:*; do
        [ -e "$intf" ] || continue
        [ -e "$intf/driver" ] || continue
        name="$(basename "$intf")"
        write_attr "$name" /sys/bus/usb/drivers/btusb/unbind 10 || \
            warn "could not unbind ${name}"
    done
fi

msg "Resetting xHCI controller ${XHCI_PCI}"
write_attr 1 "/sys/bus/pci/devices/${XHCI_PCI}/reset" 20 || \
    warn "PCI reset failed or timed out"

# The PCI reset alone often leaves this Realtek firmware session dead. A full
# xHCI unbind/bind reinitializes the controller and forces a clean USB
# enumeration, which is the operation that actually restored the radio.
sleep 3
msg "Rebinding xHCI controller ${XHCI_PCI}"
write_attr "${XHCI_PCI}" /sys/bus/pci/drivers/xhci_hcd/unbind 20 || \
    warn "xHCI unbind failed or timed out"
sleep 3
write_attr "${XHCI_PCI}" /sys/bus/pci/drivers/xhci_hcd/bind 20 || \
    warn "xHCI bind failed or timed out"

msg "Waiting for the Bluetooth USB device to reappear"
for _ in $(seq 1 30); do
    BT_USB="$(find_bt_usb || true)"
    [ -n "$BT_USB" ] && break
    sleep 1
done
if [ -n "$BT_USB" ]; then
    msg "Bluetooth USB present as ${BT_USB}"
else
    warn "Bluetooth USB did not reappear"
fi

sleep 3
timeout 20 modprobe btusb 2>/dev/null || true

msg "Starting Bluetooth and clearing rfkill"
rfkill unblock bluetooth 2>/dev/null || true
systemctl start bluetooth 2>/dev/null || true
sleep 3
timeout 15 bluetoothctl power on >/dev/null 2>&1 || true

echo
msg "Waiting for the controller to stabilize"
sleep 10

echo
msg "Adapter state"
lsusb -d "${BT_VENDOR}:${BT_PRODUCT}" 2>&1 || true
hciconfig -a 2>&1 | sed -n '1,20p' || true
timeout 10 bluetoothctl show 2>&1 | sed -n '1,20p' || true
echo
msg "Recent kernel messages"
journalctl -k --since '-2 min' --no-pager 2>/dev/null | grep -iE "hci|btusb|usb ${BT_USB}|xhci" | tail -30 || true

echo
if bt_is_healthy; then
    msg "Recovered: HCI has a valid Bluetooth address."
else
    warn "Controller is still not healthy."
    warn "Try: sudo systemctl restart bluetooth; sudo rfkill unblock bluetooth"
    warn "If that fails, reboot; if a warm reboot fails, do a cold boot."
    exit 1
fi
