#!/usr/bin/env bash
#
# install.sh - rebuild the kernel btusb driver with the RTL8822BE OEM USB IDs
# restored (ASUS FX505DT / FX705DT and other Realtek 8822BE combo cards whose
# Bluetooth half is missing from the upstream btusb ID table).
#
# Usage:
#   sudo ./install.sh            # build + install for the running kernel
#   sudo ./install.sh --dkms     # additionally register with DKMS so it
#                                # rebuilds automatically on kernel updates
set -euo pipefail

KVER="$(uname -r)"
KDIR="/lib/modules/${KVER}/build"
MODSRC="/lib/modules/${KVER}/updates/btusb-rtl8822be-fix"
MODCONF="/etc/modprobe.d/btusb.conf"
DKMSNAME="btusb-rtl8822be-fix"
DKMSVER="1.4"

msg()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root: sudo ./install.sh"
[ -d "$KDIR" ]       || die "kernel headers not found at $KDIR.
Install them first, e.g.:
  Debian/Ubuntu/Mint: sudo apt install linux-headers-$(uname -r)
  Fedora:             sudo dnf install kernel-devel-matched
  Arch:               sudo pacman -S linux-headers"

for c in gcc make patch; do
    command -v "$c" >/dev/null || die "missing dependency: $c"
done
command -v curl >/dev/null || command -v wget >/dev/null \
    || die "need curl or wget to download driver sources"

if grep -q '^CONFIG_DEBUG_INFO_BTF_MODULES=y' "/boot/config-${KVER}" 2>/dev/null \
   && ! command -v pahole >/dev/null; then
    warn "kernel builds modules with BTF but 'pahole' is missing."
    warn "Install it (Debian/Mint: sudo apt install dwarves) or BTF will be skipped."
fi

msg "Building patched btusb for kernel ${KVER}"
make clean >/dev/null 2>&1 || true
make KVER="${KVER}"
[ -f btusb.ko ] || die "build did not produce btusb.ko"

msg "Installing module to ${MODSRC}"
install -Dm644 btusb.ko "${MODSRC}/btusb.ko"
depmod -a "${KVER}"

msg "Installing btusb autosuspend override"
if [ -f "${MODCONF}" ] && ! grep -q 'Managed by btusb-rtl8822be-fix' "${MODCONF}"; then
    backup="${MODCONF}.bak.$(date +%Y%m%d%H%M%S)"
    cp -a "${MODCONF}" "${backup}"
    warn "existing ${MODCONF} backed up to ${backup}"
fi
install -Dm644 files/btusb-autosuspend.conf "${MODCONF}"

msg "Reloading Bluetooth stack"
systemctl stop bluetooth 2>/dev/null || true
rfkill unblock bluetooth 2>/dev/null || true
modprobe -r btusb 2>/dev/null || true
sleep 1
modprobe btusb
systemctl start bluetooth 2>/dev/null || true
sleep 2

if grep -qi 'RTL:' <<< "$(dmesg | tail -50)" ; then
    msg "Success! Realtek firmware download detected:"
    dmesg | grep 'hci0: RTL:' | tail -5 || true
else
    warn "no btrtl messages yet - check 'sudo dmesg | grep hci0' and try:"
    warn "  rfkill unblock bluetooth && bluetoothctl power on"
fi

bluetoothctl show 2>/dev/null | sed -n '1p;/Powered/p' || true

if [ "${1:-}" = "--dkms" ]; then
    command -v dkms >/dev/null || die "--dkms requested but dkms is not installed"
    msg "Registering with DKMS"
    mkdir -p "/usr/src/${DKMSNAME}-${DKMSVER}"
    cp -r Makefile dkms.conf files "/usr/src/${DKMSNAME}-${DKMSVER}/"
    rm -f "${MODSRC}/btusb.ko"          # DKMS will manage the module from now on
    depmod -a "${KVER}"
    dkms add      -m "$DKMSNAME" -v "$DKMSVER"
    dkms build    -m "$DKMSNAME" -v "$DKMSVER" -k "$KVER"
    dkms install  -m "$DKMSNAME" -v "$DKMSVER" -k "$KVER" --force
    modprobe -r btusb 2>/dev/null || true
    modprobe btusb
    msg "DKMS registered - the fix will rebuild automatically on kernel updates."
fi

msg "Done. If the adapter still shows DOWN, run: rfkill unblock bluetooth"
