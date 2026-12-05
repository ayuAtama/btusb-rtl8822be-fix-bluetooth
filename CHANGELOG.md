# Changelog

All notable changes to this out-of-tree `btusb` fix. The project uses a simple
integer-minor version scheme.

## 1.4 - 2026-11-30

- Rebuilt the driver from the upstream `linux-7.0.y` stable source instead of
  the Ubuntu HWE `7.0.0-43` source.
- Kept the RTL8822BE OEM USB ID restoration patch.
- Installed `options btusb enable_autosuspend=0` via `/etc/modprobe.d/btusb.conf`.
- Dropped the Ryzen remote-wakeup quirk; it did not address the disconnect
  regression and was based on an Ubuntu-only `BTUSB_WAKEUP_BROKEN` code path.
- Result on `7.0.0-43-generic`: the adapter stayed up for roughly 20-34 minutes
  instead of 3 minutes, then could still disconnect. A
  `rtw88_8822be ... coex request time out` message appeared before one reset.
- Added `scripts/stabilize-bt.sh` and `scripts/disable-wifi-powersave.sh` as
  optional power-management mitigations.

## 1.3 - 2026-11-30 (rejected, never committed)

- Built from the exact Ubuntu `applied/7.0.0-43.43_24.04.1` source with only the
  OEM USB ID patch and `enable_autosuspend=0`.
- Firmware downloaded successfully, but the USB device disappeared within
  roughly 3 minutes and then re-enumerated with `error -71`.
- Rejected because it was worse than the stable-source build and did not fix
  the disconnect.

## 1.2 - 2026-11-23

- Added `files/rtl8822be-ryzen-wakeup.patch`: set `BTUSB_WAKEUP_BROKEN` and
  disabled USB wakeup capability for RTL8822BE OEM IDs on Ryzen direct
  root-hub children.
- Intended to fix suspend/resume enumeration failures seen with `1.1`.
- Not sufficient: the adapter still disconnected during normal use on
  `7.0.0-43-generic`.

## 1.1 - 2026-11-23

- Pinned Bluetooth sources to the exact Ubuntu HWE git ref derived from
  `/proc/version_signature`, with a fallback to the current
  `noble-security`/`noble-updates` applied branch.
- Added `.source-ref` provenance and patch fuzz handling.
- On `7.0.0-43-generic` the adapter dropped within a few minutes. Source diffing
  showed that Ubuntu's `btusb.c` contains reset/autosuspend commits that are not
  in upstream `linux-7.0.y`.

## 1.0 - 2026-08-24

- Initial release.
- Fetched `btusb.c` and headers from the upstream `linux-<maj>.<min>.y` stable
  branch and restored eleven missing RTL8822BE OEM USB IDs.
- Worked on `7.0.0-30`, `7.0.0-34`, and `7.0.0-38-generic`.
