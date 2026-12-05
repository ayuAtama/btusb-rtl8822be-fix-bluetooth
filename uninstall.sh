#!/usr/bin/env bash
#
# uninstall.sh - remove the patched btusb module and restore the distro one.
set -euo pipefail

DKMSNAME="btusb-rtl8822be-fix"
DKMSVER="1.4"
KVER="$(uname -r)"
MODCONF="/etc/modprobe.d/btusb.conf"

msg() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo ./uninstall.sh"; exit 1; }

if command -v dkms >/dev/null && dkms status -m "$DKMSNAME" 2>/dev/null | grep -q .; then
    msg "Removing DKMS module"
    dkms remove -m "$DKMSNAME" -v "$DKMSVER" --all || true
    rm -rf "/usr/src/${DKMSNAME}-${DKMSVER}"
else
    rm -f "/lib/modules/${KVER}/updates/btusb-rtl8822be-fix/btusb.ko"
    rmdir "/lib/modules/${KVER}/updates/btusb-rtl8822be-fix" 2>/dev/null || true

    # Legacy install style (overwrote the distro module) - restore backup if present
    ORIG="/lib/modules/${KVER}/kernel/drivers/bluetooth/btusb.ko.zst.orig"
    if [ -f "$ORIG" ]; then
        msg "Restoring original btusb.ko.zst from backup"
        mv "$ORIG" "/lib/modules/${KVER}/kernel/drivers/bluetooth/btusb.ko.zst"
    fi
fi

if [ -f "${MODCONF}" ] && grep -q 'Managed by btusb-rtl8822be-fix' "${MODCONF}"; then
    msg "Removing btusb autosuspend override"
    rm -f "${MODCONF}"
fi

depmod -a "${KVER}"
systemctl stop bluetooth 2>/dev/null || true
modprobe -r btusb 2>/dev/null || true
sleep 1
modprobe btusb
systemctl start bluetooth 2>/dev/null || true
msg "Uninstalled - stock distro btusb driver is active again."
