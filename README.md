# btusb-rtl8822be-fix

Fix for Realtek RTL8822BE Bluetooth combo cards whose Bluetooth half is sold
under OEM USB IDs that upstream `btusb` did not carry in its device table.
Tested on an ASUS FX505DT (`13d3:3537`) running Ubuntu/Linux Mint with the
`7.0.0` HWE kernel series.

Version `1.1` also fixes a second failure mode seen after kernel updates: the
driver must be built from the **exact source used by the installed kernel**,
not from a moving upstream branch tip.

Version `1.2` adds a targeted Ryzen remote-wakeup quirk for RTL8822BE OEM IDs
after live validation showed the adapter dying on S3 resume.

---

## TL;DR

```bash
git clone <this-repo> && cd btusb-rtl8822be-fix
sudo ./install.sh --dkms
```

Then toggle Bluetooth on or run `bluetoothctl power on`.

If Bluetooth worked briefly and then disappeared after a kernel update or S3
resume, use `1.2+`; older builds could silently use source from a different
kernel point release and did not disable broken RTL8822BE remote wakeup.

---

## Symptoms

### Original missing-USB-ID failure

- Bluetooth toggle does nothing / `No default controller available`
- `rfkill` shows the adapter unblocked but `hciconfig hci0` stays `DOWN`
- Kernel log contains:

```text
Bluetooth: hci0: Opcode 0x0c77 failed: -56
bluetoothd: No default controller available
```

Check it with:

```bash
lsusb | grep -i bluetooth
sudo dmesg | grep -iE 'hci0|btusb'
```

### Post-update disconnect regression

- Firmware loads and Bluetooth works briefly.
- A Bluetooth keyboard/headset may connect, or the laptop may enter S3 suspend.
- The adapter then disappears from `hciconfig` and `bluetoothctl` and stays
  absent until the USB device or laptop is power-cycled.
- Kernel log shows an initial successful firmware load, then USB
  disconnect/re-enumeration and Realtek firmware failures:

```text
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
Bluetooth: hci0: RTL: fw version 0xab6b705c
usb 1-4: USB disconnect, device number 4
Bluetooth: hci0: RTL: RTL: Read reg16 failed (-19)
Bluetooth: hci0: unexpected event for opcode 0xfc61
Bluetooth: hci0: RTL: download fw command failed (-71)
```

This is **not** the original missing-ID bug. The IDs are present and firmware
download initially succeeds. It is a kernel/source mismatch or a new kernel
regression that must be diagnosed against the exact kernel source.

---

## Root cause

### 1. Why the original fix exists

The RTL8822BE combo card exposes its Bluetooth half as USB `13d3:3537`
(`IMC Networks Bluetooth Radio`). Stock `btusb.c` contains Realtek entries but
was missing the RTL8822BE OEM ID table entries in this repo's target kernels.

Without a matching ID:

1. The generic USB Bluetooth class match is used and `BTUSB_REALTEK` is not
   set.
2. `btrtl` firmware loading (`rtl_bt/rtl8822b_fw.bin` plus
   `rtl_bt/rtl8822b_config.bin`) never happens.
3. The controller runs from ROM firmware.
4. Newer kernels query `Read_Sync_Train_Parameters` (`0x0c77`); the ROM
   advertises the feature but rejects the command with `-56`, and HCI init
   aborts.

Adding the IDs back enables the Realtek path:

```text
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_config.bin
Bluetooth: hci0: RTL: fw version 0xab6b705c
```

### 2. Why version `1.1` exists

The original build script downloaded `drivers/bluetooth/*` from the moving
`linux-7.0.y` stable branch. That is not the same thing as the Ubuntu HWE
kernel source installed under `/lib/modules/<kver>/build`.

Between the known-good `7.0.0-38` kernel and `7.0.0-43`, the distro Bluetooth
sources changed significantly, including:

- `btusb` endpoint lookup was replaced with `usb_find_common_endpoints()`.
- `btusb` began storing the matched `usb_device_id` in `btusb_data`.
- `btusb` added reset tracking and changed autosuspend/remote-wakeup behavior.
- `btusb` gained `BTUSB_BROKEN_EXT_SCAN` and quirk handling.
- `btrtl` firmware-section parsing changed.
- `hci_sync` and `hci_conn` connection/refcount/scan paths changed.

A `btusb.ko` compiled from a different point in that stream can load because
the module `vermagic` matches the target kernel, but its logic no longer
matches the `btrtl`, HCI core, and USB behavior of that kernel. The result can
be a controller that initializes, works briefly, then drops off the USB bus.

Version `1.1` fixes this class of failure by selecting Bluetooth source files
from the exact Ubuntu HWE git ref implied by `/proc/version_signature`, with a
fallback to the current distro branch when no exact applied tag exists. The
chosen source base and ref are printed during build and stored in
`.source-ref`.

The generated `btusb.c` is ignored by git and must not be edited directly.
Permanent fixes belong in `files/*.patch` plus build logic.

### 3. Why version `1.2` exists

Live validation of `1.1` on `7.0.0-43-generic` showed a clean firmware load at
boot, followed by `PM: suspend entry (deep)` and, on resume, repeated
`usb 1-4: device descriptor read/64, error -71`, `device not accepting address`,
and `unable to enumerate USB device`. The RTL8822BE Bluetooth USB device then no
longer appeared in `lsusb`.

Ubuntu `7.0.0-43` added a `BTUSB_WAKEUP_BROKEN` flag for adapters whose remote
wakeup can leave the USB interface completely unresponsive until a power cycle,
but upstream only applies it to two MediaTek IDs on Ryzen. The ASUS FX505DT is a
Ryzen laptop and the RTL8822BE is a direct child of the xHCI root hub, so version
`1.2` applies the same quirk to the restored RTL8822BE OEM IDs and disables USB
wakeup capability for that device.

This is a device-specific suspend/wakeup quirk, not a blanket autosuspend-only
workaround. Bluetooth wake-from-suspend for this adapter is intentionally
disabled because that wakeup path is the observed trigger.

---

## Affected USB IDs

| USB ID      | Card / typical vendor               |
| ----------- | ----------------------------------- |
| `13d3:3537` | ASUS FX505DT/FX705DT (IMC Networks) |
| `13d3:3526` | ASUS                                |
| `13d3:3531` | ASUS                                |
| `13d3:3536` | Azurewave                           |
| `13d3:3545` | ECS                                 |
| `04ca:4004` | ASUS/Azurewave                      |
| `04c5:15d7` | Fujitsu                             |
| `0b05:185c` | ASUS                                |
| `0b05:1865` | ASUS                                |
| `0bda:b023` | Generic Realtek                     |
| `0bda:b822` | Generic Realtek                     |

If `lsusb` shows one of these and Bluetooth never starts, this repo's original
fix applies. If firmware loads but the adapter vanishes later, use the
post-update diagnostic flow below.

---

## Requirements

- Matching kernel headers for the running kernel
- `gcc`, `make`, `patch`, and `curl` or `wget`
- `pahole` (package `dwarves`) if the kernel enables module BTF
- `dkms` if using `--dkms`

Debian/Ubuntu/Mint:

```bash
sudo apt install build-essential patch curl linux-headers-$(uname -r) dwarves libelf-dev libssl-dev dkms
```

Fedora:

```bash
sudo dnf install kernel-devel-matched gcc make patch curl elfutils-libelf-devel openssl-devel dwarves dkms
```

Arch:

```bash
sudo pacman -S --needed base-devel patch curl pahole "<your-kernel>-headers" dkms
```

---

## Install

```bash
sudo ./install.sh            # build + install for the running kernel
sudo ./install.sh --dkms     # same, plus automatic rebuild on kernel updates
```

What the script does:

1. Detects the running kernel with `uname -r`.
2. Asks the kernel build tree for the exact kernel release.
3. Selects Bluetooth source:
   - explicit `BTUSB_SOURCE_REF`/`BTUSB_SOURCE_BASE` if supplied;
   - exact Ubuntu applied tag derived from `/proc/version_signature`;
   - current Ubuntu `noble-security`/`noble-updates` applied branch;
   - upstream `linux-7.0.y` only as a non-Ubuntu fallback.
4. Downloads `btusb.c`, `btintel.h`, `btbcm.h`, `btrtl.h`, and `btmtk.h`.
5. Applies `files/rtl8822be-oem-ids.patch` when the IDs are missing.
6. Builds and installs to
   `/lib/modules/<kver>/updates/btusb-rtl8822be-fix/` without replacing the
   distro module.
7. Reloads `btusb` and restarts `bluetooth.service`.
8. With `--dkms`, registers `btusb-rtl8822be-fix/1.1`.

Manual build:

```bash
make KVER=$(uname -r)
sudo install -Dm644 btusb.ko "/lib/modules/$(uname -r)/updates/btusb-rtl8822be-fix/btusb.ko"
sudo depmod -a $(uname -r)
sudo systemctl stop bluetooth && sudo modprobe -r btusb && sudo modprobe btusb && sudo systemctl start bluetooth
```

To force an exact source ref:

```bash
make clean
make KVER=$(uname -r) \
  BTUSB_SOURCE_REF="refs/tags/applied/7.0.0-38.38_24.04.4"
sudo ./install.sh --dkms
```

---

## Verify

```bash
uname -r
modinfo btusb | grep -E '^(filename|version|vermagic):'
cat .source-ref
sudo dmesg | grep 'hci0: RTL:'
bluetoothctl show
bluetoothctl scan on
```

Healthy firmware output:

```text
hci0: RTL: examining hci_ver=07 ... lmp_subver=8822
hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
hci0: RTL: loading rtl_bt/rtl8822b_config.bin
hci0: RTL: fw version 0xab6b705c
```

After install, confirm the adapter remains present for at least several
minutes with a device connected:

```bash
watch -n 2 'bluetoothctl show; lsusb -d 13d3:3537'
sudo journalctl -k -f
```

---

## Future regression playbook

Use this when a later kernel update makes Bluetooth fail again.

### Step 1: identify the failure class

Run:

```bash
uname -r
lsusb -d 13d3:3537
sudo dmesg | grep -iE 'hci0|btusb|usb 1-[0-9]+: USB disconnect|Resetting usb device'
modinfo btusb | grep -E '^(filename|version|vermagic):'
```

- No `RTL:` lines and `Opcode 0x0c77 failed: -56`: missing USB ID path.
- `RTL: fw version 0xab6b705c` followed by `USB disconnect` or
  `download fw command failed`: post-init regression/source mismatch path.

### Step 2: capture evidence

Boot the last known-good kernel and the new kernel, power-cycle the adapter,
and capture logs on both:

```bash
journalctl -b -k > ~/bt-$(uname -r).log
sudo btmon -w ~/btmon-$(uname -r).log
```

Look for:

- `Opcode 0x200c failed: -110`
- `Opcode 0x2042 failed`
- `unexpected event for opcode 0xfc61`
- `Read reg16 failed`
- `download fw command failed`
- `Resetting usb device`
- `failed to resubmit`
- `USB disconnect`

Record the exact command line and data from:

```bash
cat /proc/version_signature
cat .source-ref
```

`.source-ref` exists in the DKMS build directory under
`/var/lib/dkms/btusb-rtl8822be-fix/<version>/build/.source-ref`.

### Step 3: check whether the build used the right source

Rebuild verbosely:

```bash
make clean
make KVER=$(uname -r) prepare
cat .source-ref
```

The ref should match the running kernel version from
`/proc/version_signature`. If it falls back to a branch such as
`applied/ubuntu/noble-security`, verify that branch actually points to the
running kernel. If not, set `BTUSB_SOURCE_REF` explicitly to the exact applied
tag from:

```text
https://git.launchpad.net/ubuntu/+source/linux-hwe-7.0
```

Do not trust a build whose source ref is merely `linux-7.0.y` on an Ubuntu
HWE kernel.

### Step 4: diff the good and bad kernel sources

Use the Ubuntu package changelog and git refs:

```text
https://launchpad.net/ubuntu/+source/linux-hwe-7.0/+changelog
https://git.launchpad.net/ubuntu/+source/linux-hwe-7.0
```

Compare at least:

```text
drivers/bluetooth/btusb.c
drivers/bluetooth/btrtl.c
drivers/bluetooth/btrtl.h
net/bluetooth/hci_core.c
net/bluetooth/hci_sync.c
net/bluetooth/hci_conn.c
include/net/bluetooth/hci.h
include/net/bluetooth/hci_core.h
```

Focus on Realtek setup, USB reset/autosuspend, endpoint lookup, scan quirks,
and HCI initialization. The same adapter ID and firmware can behave differently
if any of those changed.

### Step 5: implement the permanent fix in this repo

- Put source changes in a new file under `files/`, not in generated `btusb.c`.
- Add the patch to the `$(STAMP)` dependencies in `Makefile`.
- If a new USB ID is needed, extend `files/rtl8822be-oem-ids.patch`.
- Bump `DKMSVER` in `install.sh` and `PACKAGE_VERSION` in `dkms.conf`.
- Keep the previous DKMS version installed until the new one is validated.

If the regression is in `btrtl.c`, `hci_core.c`, `hci_sync.c`, or
`hci_conn.c`, this out-of-tree `btusb` module cannot replace those
in-kernel files. In that case the correct fix is a distro/upstream kernel
patch or a targeted quirk applied from `btusb_probe()` only if the kernel API
allows it safely.

### Step 6: validate

```bash
bash -n install.sh
make clean
make KVER=$(uname -r)
sudo ./install.sh --dkms
sudo modinfo btusb | grep -E '^(filename|version):'
```

Then reboot into the affected kernel, power-cycle the adapter, connect a
Bluetooth device, and watch for at least 15 minutes:

```bash
sudo journalctl -k -f
watch -n 2 'bluetoothctl show; lsusb -d 13d3:3537'
```

Acceptance criteria:

- no `Opcode 0x0c77 failed: -56`
- no `usb 1-x: USB disconnect` after firmware load
- no `Read reg16 failed`
- no `download fw command failed (-71)`
- `bluetoothctl show` continues to report a controller

### Step 7: report upstream if needed

If the exact-source build still fails, attach both good/bad logs, the
`lsusb -v -d 13d3:3537` output, `/proc/version_signature`, `.source-ref`, and
the source diff summary. Useful references:

```text
https://bugs.launchpad.net/ubuntu/+source/linux/+bug/2174243
https://bugs.launchpad.net/ubuntu/+source/linux/+bug/2167211
https://bugzilla.kernel.org/enter_bug.cgi?product=Drivers
```

Similar Realtek reports exist for RTL8761BU reset loops; do not assume they are
the same bug, but they are useful examples of how to capture evidence.

---

## Temporary mitigation

Before a permanent patch is ready:

1. Boot the last known-good kernel.
2. Power-cycle the laptop or the USB port; the adapter may be wedged.
3. Try a different USB port if available.
4. Disable autosuspend only as a diagnostic, not as the primary fix:

```bash
echo 'options btusb enable_autosuspend=0' | sudo tee /etc/modprobe.d/btusb-no-autosuspend.conf
sudo update-initramfs -u
```

Remove that file after testing if it does not help. Similar Realtek reset-loop
reports have shown autosuspend is not always the cause.

---

## Uninstall / rollback

```bash
sudo ./uninstall.sh
```

If DKMS `1.1` regresses and `1.0` is still registered:

```bash
sudo dkms remove btusb-rtl8822be-fix/1.1 --all
sudo dkms install btusb-rtl8822be-fix/1.0 --all
sudo depmod -a
sudo modprobe -r btusb && sudo modprobe btusb
```

The backup branch `backup/7.0.0-43-generic` points to the pre-`1.1` commit for
local recovery.

---

## License

The patched source is derived from the Linux kernel (`drivers/bluetooth/btusb.c`),
licensed under GPL-2.0-only. See [LICENSE](LICENSE).
