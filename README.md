# btusb-rtl8822be-fix

Fix for Realtek RTL8822BE Bluetooth combo cards whose Bluetooth half is sold
under OEM USB IDs that upstream `btusb` does not carry in its device table.
Tested on an ASUS FX505DT (`13d3:3537`) running Ubuntu/Linux Mint with the
`7.0.0` HWE kernel series.

The project exists because the stock driver on these machines never loads the
Realtek firmware: the adapter binds through the generic USB Bluetooth class
match, `BTUSB_REALTEK` is not set, and HCI initialization fails. Restoring the
missing IDs makes firmware download work. A second, harder problem appears on
some newer kernels: the adapter initializes, runs for a while, and then drops
off the USB bus.

## Current status

| Version | Source used | Result on `7.0.0-43` / `7.0.0-44` |
| ------- | ----------- | ---------------------------------- |
| `1.0` | upstream `linux-<maj>.<min>.y` | works on `7.0.0-30/34/38`; drops on `7.0.0-43` |
| `1.1` | exact Ubuntu HWE ref / fallback branch | drops after a few minutes |
| `1.2` | `1.1` + Ryzen wakeup quirk | still drops during normal use |
| `1.3` | exact Ubuntu `7.0.0-43` source | firmware loads, drops in about 3 minutes; rejected |
| `1.4` | upstream `linux-7.0.y` + OEM IDs | best 43 result, about 20-34 minutes; still resets on 44 (about 4 minutes in the 2026-12-08 boot) |

`1.4` is the latest version and is the recommended build for `7.0.0-43` and
`7.0.0-44`. It is an improvement, not a complete cure. On the test machine the
adapter still eventually reset, sometimes preceded by:

```text
rtw88_8822be 0000:04:00.0: coex request time out
usb 1-4: USB disconnect, device number N
```

On `7.0.0-44`, recovery without rebooting was verified: an xHCI PCI reset alone
did not bring the device back, but xHCI unbind/bind did. The watchdog in
`scripts/` automates that recovery.

If you need a machine that stays connected for hours, the most reliable
configuration found so far is the last known-good kernel (`7.0.0-38-generic`)
with `1.0`. If you must stay on `7.0.0-43` or `7.0.0-44`, install `1.4`, apply
the power-management mitigations, and install the recovery watchdog.

See [CHANGELOG.md](CHANGELOG.md) for the full version history.

## TL;DR

```bash
git clone <this-repo> && cd btusb-rtl8822be-fix-bluetooth
sudo ./install.sh --dkms
rfkill list
sudo rfkill unblock bluetooth
bluetoothctl power on
```

If Bluetooth works briefly and then disappears, first check `rfkill` and then
read [Known limitations](#known-limitations). The remaining resets are not
fixed by Bluetooth timeout settings.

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

- Firmware loads and Bluetooth works for a while.
- A keyboard, mouse, or headset connects normally.
- Later the adapter disappears from `hciconfig`, `lsusb`, and `bluetoothctl`.
- It may re-enumerate repeatedly and fail with USB errors.
- Kernel log shows a successful Realtek init followed by disconnect:

```text
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_config.bin
Bluetooth: hci0: RTL: fw version 0xab6b705c
usb 1-4: USB disconnect, device number 4
Bluetooth: hci0: RTL: RTL: Read reg16 failed (-19)
Bluetooth: hci0: unexpected event for opcode 0xfc61
Bluetooth: hci0: RTL: download fw command failed (-71)
Bluetooth: hci0: command tx timeout
Bluetooth: hci0: Resetting usb device.
```

This is **not** the original missing-ID bug. The IDs are present and firmware
download succeeds. It is a kernel-source, reset, wakeup, or coexistence issue.
Version `1.4` reduces the frequency but does not eliminate it on every machine.

### Soft-blocked controller at login

A separate failure can look like a driver crash:

- The USB adapter is present in `lsusb -d 13d3:3537`.
- `bluetoothctl show` reports the controller with `Powered: no`.
- `rfkill list` shows `hci0` with `Soft blocked: yes` and `Hard blocked: no`.
- `bluetoothctl power on` fails with `org.bluez.Error.Failed`.
- Paired keyboard/mouse do not reconnect at the login screen.

This is BlueZ/rfkill state, not a missing firmware or USB ID problem. Clear it
with:

```bash
sudo rfkill unblock bluetooth
bluetoothctl power on
```

---

## Root cause

### 1. Why the original fix exists

The RTL8822BE combo card exposes its Bluetooth half as USB `13d3:3537`
(`IMC Networks Bluetooth Radio`). Stock `btusb.c` contains many Realtek
entries, but the RTL8822BE OEM ID table entries used by these laptops were
missing from the target kernels.

Without a matching ID:

1. The generic USB Bluetooth class match is used and `BTUSB_REALTEK` is not set.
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

### 2. Why version `1.1` failed on `7.0.0-43`

The original build script downloaded `drivers/bluetooth/*` from the moving
`linux-7.0.y` stable branch. Version `1.1` changed this to select the exact
Ubuntu HWE git ref implied by `/proc/version_signature`.

That looked correct on paper, but the Ubuntu `7.0.0-43` `btusb.c` contains
additional reset and remote-wakeup commits that are not in upstream
`linux-7.0.y`, including `BTUSB_RESET`, `BTUSB_WAKEUP_BROKEN`, autosuspend
balancing in the reset path, and a `btusb_suspend()` `-EBUSY` workaround.

On this adapter those changes were harmful. `1.1` initialized successfully and
then dropped after a few minutes. A source diff between the stable branch and
the Ubuntu tag made the difference visible:

```text
BTUSB_RESET
BTUSB_WAKEUP_BROKEN
btusb_suspend() -EBUSY wakeup handling
usb_autopm_get_interface / usb_autopm_put_interface balancing
```

### 3. Why version `1.2` was not enough

Ubuntu `7.0.0-43` applies `BTUSB_WAKEUP_BROKEN` to two MediaTek IDs on Ryzen.
The ASUS FX505DT is a Ryzen laptop and the RTL8822BE is a direct child of the
xHCI root hub, so `1.2` applied the same quirk to the restored RTL8822BE OEM
IDs and disabled USB wakeup capability for the device.

This matched the observed suspend/resume enumeration failure but did **not**
explain the normal-use disconnects. The adapter still dropped while the machine
was awake, so the wakeup quirk was not the root cause.

### 4. Why version `1.3` was rejected

`1.3` was built from the exact Ubuntu `applied/7.0.0-43.43_24.04.1` source with
only the OEM ID patch and `enable_autosuspend=0`.

It compiled and loaded cleanly, and Realtek firmware initialization succeeded,
but the USB device disappeared within roughly three minutes:

```text
Bluetooth: hci0: RTL: fw version 0xab6b705c
usb 1-4: USB disconnect, device number 2
usb 1-4: new full-speed USB device number 3 using xhci_hcd
usb 1-4: device descriptor read/64, error -71
```

`1.3` was worse than the stable-source approach later used by `1.4` and was
removed from DKMS. It was never committed.

### 5. Why version `1.4` is better

`1.4` goes back to the upstream `linux-7.0.y` Bluetooth source that `1.0` used,
then restores only the OEM USB IDs. It also installs
`options btusb enable_autosuspend=0`.

On `7.0.0-43-generic` this produced the longest run observed for that kernel,
roughly 20-34 minutes instead of 3 minutes, before a possible reset. The
resulting module was:

```text
vermagic: 7.0.0-43-generic
srcversion: 3F30B743BB862902A69938C
```

The improvement confirms that the Ubuntu-only reset/wakeup commits contribute
to the failure. It also shows they are not the whole story.

### 6. Remaining coexistence/power-management instability

After `1.4` was installed, the adapter still reset after longer use. One reset
was preceded by a Wi-Fi coexistence timeout:

```text
rtw88_8822be 0000:04:00.0: coex request time out
usb 1-4: USB disconnect, device number 2
```

The Wi-Fi half also logged:

```text
rtw88_8822be 0000:04:00.0: firmware failed to leave lps state
```

These messages point at power management and Wi-Fi/Bluetooth coexistence on the
shared RTL8822B radio. Optional mitigations are provided in
[Stability mitigations](#stability-mitigations). In testing they reduced
symptoms but did not fully prevent a later reset, so treat them as partial.

### 7. Login page and rfkill soft block

After a reboot the USB device can be present while BlueZ cannot power the
controller:

```text
1: hci0: Bluetooth
    Soft blocked: yes
    Hard blocked: no
```

`bluetoothctl power on` fails until the block is cleared:

```bash
sudo rfkill unblock bluetooth
bluetoothctl power on
```

Always check this before concluding that a kernel update broke the driver again.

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
3. Downloads `btusb.c`, `btintel.h`, `btbcm.h`, `btrtl.h`, and `btmtk.h` from
   the upstream `linux-<maj>.<min>.y` stable branch.
4. Applies `files/rtl8822be-oem-ids.patch` when the IDs are missing.
5. Builds and installs to
   `/lib/modules/<kver>/updates/btusb-rtl8822be-fix/` without replacing the
   distro module.
6. Installs `files/btusb-autosuspend.conf` as
   `/etc/modprobe.d/btusb.conf` to disable `btusb` autosuspend.
7. Reloads `btusb` and restarts `bluetooth.service`.
8. With `--dkms`, registers `btusb-rtl8822be-fix/1.4`.

Manual build:

```bash
make KVER=$(uname -r)
sudo install -Dm644 btusb.ko "/lib/modules/$(uname -r)/updates/btusb-rtl8822be-fix/btusb.ko"
sudo install -Dm644 files/btusb-autosuspend.conf /etc/modprobe.d/btusb.conf
sudo depmod -a $(uname -r)
sudo systemctl stop bluetooth
sudo modprobe -r btusb
sudo modprobe btusb
sudo systemctl start bluetooth
```

After the first install, a reboot is recommended so the module and modprobe
configuration are applied from a clean state.

---

## Verify

```bash
uname -r
modinfo btusb | grep -E '^(filename|version|vermagic):'
sudo dmesg | grep 'hci0: RTL:'
rfkill list
sudo rfkill unblock bluetooth
bluetoothctl power on
bluetoothctl show
bluetoothctl devices Connected
```

Healthy firmware output:

```text
hci0: RTL: examining hci_ver=07 ... lmp_subver=8822
hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
hci0: RTL: loading rtl_bt/rtl8822b_config.bin
hci0: RTL: fw version 0xab6b705c
```

Confirm the module is the DKMS build:

```bash
dkms status | grep btusb-rtl8822be-fix
modinfo -F filename btusb
cat /sys/module/btusb/parameters/enable_autosuspend
cat /sys/module/btusb/srcversion
```

Expected for the validated `7.0.0-43` build:

```text
btusb-rtl8822be-fix/1.4, 7.0.0-43-generic, x86_64: installed
/lib/modules/7.0.0-43-generic/updates/dkms/btusb.ko.zst
N
3F30B743BB862902A69938C
```

Monitor stability with a device connected:

```bash
watch -n 2 'bluetoothctl show; lsusb -d 13d3:3537'
sudo journalctl -k -f
```

---

## Stability mitigations

These are optional and only apply to the RTL8822BE combo radio. They target
Wi-Fi/Bluetooth coexistence and power management, not the USB ID bug.

### Automated

```bash
sudo ./scripts/stabilize-bt.sh
sudo ./scripts/disable-wifi-powersave.sh
sudo reboot
```

`scripts/stabilize-bt.sh`:

- writes `/etc/modprobe.d/rtw88.conf` with
  `options rtw88_core disable_lps_deep=Y` and
  `options rtw88_pci disable_aspm=Y`;
- adds `usbcore.autosuspend=-1 pcie_aspm=off` to the GRUB command line;
- sets `power/control` to `off` for the BT xHCI controller and Wi-Fi PCI
  device.

`scripts/disable-wifi-powersave.sh`:

- writes
  `/etc/NetworkManager/conf.d/99-bluetooth-stability.conf` with
  `wifi.powersave=2`;
- restarts NetworkManager;
- runs `iw dev <iface> set power_save off` when `iw` is available.

### Manual

Disable `btusb` autosuspend only as an additional diagnostic or mitigation:

```bash
echo 'options btusb enable_autosuspend=0' | sudo tee /etc/modprobe.d/btusb.conf
sudo update-initramfs -u
```

Check Wi-Fi power saving:

```bash
iw dev wlp4s0 get power_save
nmcli -f 802-11-wireless.powersave connection show
```

Check the current power-management state:

```bash
cat /proc/cmdline
cat /sys/module/usbcore/parameters/autosuspend
cat /sys/module/rtw88_core/parameters/disable_lps_deep
cat /sys/module/rtw88_pci/parameters/disable_aspm
cat /sys/bus/pci/devices/0000:05:00.3/power/control
cat /sys/bus/pci/devices/0000:04:00.0/power/control
```

The PCI addresses above are from the test machine. Use `readlink -f
/sys/class/bluetooth/hci0/device` and the rtw88 netdev path on other systems.

---

## Known limitations

- `1.4` is the best build found for `7.0.0-43`/`7.0.0-44`, but it does not
  guarantee an indefinite connection. The adapter can still reset after a few
  minutes on `7.0.0-44` or roughly 20-80 minutes on `7.0.0-43`, even with all
  power-management mitigations applied. The longest validated `43` run failed
  after about 78 minutes.
- The remaining failure is consistent with a low-level RTL8822B firmware,
  xHCI, or Wi-Fi/Bluetooth coexistence problem. An out-of-tree `btusb` module
  cannot replace `btrtl`, the HCI core, `rtw88`, or the xHCI driver.
- The power-management mitigations in `scripts/` reduced the symptoms on the
  test machine but did not eliminate the reset in every session.
- The most reliable configuration observed is `7.0.0-38-generic` with DKMS
  `1.0`. Keep that kernel installed if long uninterrupted Bluetooth sessions
  matter.
- Bluetooth wake-from-suspend is not reliable on this adapter. Do not expect a
  paired keyboard to wake the laptop from S3.
- The build downloads the tip of `linux-<maj>.<min>.y`, not a pinned commit.
  DKMS rebuilds after a kernel update can therefore pick up newer stable
  source. If reproducibility matters, mirror the five `drivers/bluetooth`
  files and pin them locally.

If a new kernel makes Bluetooth fail again, do not assume the ID patch broke.
Capture logs and follow the regression playbook.

---

## Future regression playbook

### Step 1: identify the failure class

```bash
uname -r
lsusb -d 13d3:3537
sudo dmesg | grep -iE 'hci0|btusb|usb 1-[0-9]+: USB disconnect|Resetting usb device'
modinfo btusb | grep -E '^(filename|version|vermagic):'
rfkill list
bluetoothctl show
bluetoothctl devices Connected
```

- No `RTL:` lines and `Opcode 0x0c77 failed: -56`: missing USB ID path.
- `RTL: fw version 0xab6b705c` followed by `USB disconnect`,
  `command tx timeout`, `Resetting usb device`, or `download fw command
  failed`: post-init reset/HCI/USB regression.
- `hci0: Soft blocked: yes` with the adapter present in `lsusb`: rfkill/BlueZ
  state; unblock and power on before blaming the driver.
- `rtw88_8822be ... coex request time out` or
  `firmware failed to leave lps state`: Wi-Fi/Bluetooth coexistence or power
  management; try the stability mitigations and test with Wi-Fi disabled.

### Step 2: capture evidence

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

Record:

```bash
cat /proc/version
cat /proc/version_signature 2>/dev/null || true
cat /proc/cmdline
dkms status | grep btusb-rtl8822be-fix
modinfo btusb | grep -E '^(filename|version|vermagic):'
```

### Step 3: confirm the build is using the intended source

`1.4` downloads from the stable branch matching the running kernel series:

```bash
make clean
make KVER=$(uname -r) prepare
grep -n 'USB_DEVICE(0x13d3, 0x3537)' btusb.c
```

If the OEM IDs are already present, the ID patch is skipped. If the grep fails,
the patch did not apply and the build must not be installed.

### Step 4: compare good and bad kernel sources

Useful references:

```text
https://launchpad.net/ubuntu/+source/linux-hwe-7.0/+changelog
https://git.launchpad.net/ubuntu/+source/linux-hwe-7.0
https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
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

On this hardware, the Ubuntu-only `btusb` reset/wakeup changes are a known
suspect. Do not assume that a newer distro source is automatically better for
this adapter.

### Step 5: implement a permanent fix

- Put source changes in a new file under `files/`, not in generated `btusb.c`.
- Add the patch to the `$(STAMP)` dependencies and the `patch` sequence in the
  `Makefile`.
- If a new USB ID is needed, extend `files/rtl8822be-oem-ids.patch`.
- Bump `DKMSVER` in `install.sh` and `uninstall.sh` and `PACKAGE_VERSION` in
  `dkms.conf`.
- Keep the previous DKMS version installed until the new one is validated.
- Update `CHANGELOG.md`, the README status table, and `BUG_REPORT.md`.

If the regression is in `btrtl.c`, `hci_core.c`, `hci_sync.c`, `hci_conn.c`, or
`rtw88`, this out-of-tree `btusb` module cannot replace those in-kernel files.
The correct fix is then a distro/upstream kernel patch or a targeted quirk
applied from `btusb_probe()` only when the API allows it safely.

### Step 6: validate

```bash
bash -n install.sh
bash -n uninstall.sh
bash -n scripts/stabilize-bt.sh
bash -n scripts/disable-wifi-powersave.sh
bash -n scripts/recover-bt.sh
bash -n scripts/bt-watchdog.sh
bash -n scripts/install-bt-watchdog.sh
make clean
make KVER=$(uname -r)
sudo ./install.sh --dkms
sudo modinfo btusb | grep -E '^(filename|version):'
```

Then reboot, clear rfkill, connect a keyboard/mouse, and watch for at least 45
minutes:

```bash
sudo journalctl -k -f
watch -n 2 'bluetoothctl show; lsusb -d 13d3:3537'
```

Acceptance criteria:

- no `Opcode 0x0c77 failed: -56`
- no `usb 1-x: USB disconnect` after firmware load
- no `Read reg16 failed`
- no `download fw command failed (-71)`
- no `command tx timeout` or `Resetting usb device`
- `rfkill list` shows `hci0` unblocked
- `bluetoothctl show` continues to report `Powered: yes`
- paired keyboard/mouse reconnect and remain connected

### Step 7: report upstream if needed

If the exact-source build still fails, attach good/bad logs, `lsusb -v -d
13d3:3537`, `/proc/version_signature`, `/proc/cmdline`, module provenance, and
the source diff summary. Useful references:

```text
https://bugs.launchpad.net/ubuntu/+source/linux/+bug/2174243
https://bugs.launchpad.net/ubuntu/+source/linux/+bug/2167211
https://bugzilla.kernel.org/enter_bug.cgi?product=Drivers
```

Similar Realtek reports exist for RTL8761BU reset loops. They are useful
examples of how to capture evidence, but do not assume they are the same bug.

---

## Temporary mitigation

### Recover a wedged controller without rebooting

When `lsusb` still shows `13d3:3537` but `bluetoothctl show` reports
`No default controller available` or the HCI device is stuck at
`BD Address: 00:00:00:00:00:00`, the firmware/HCI is wedged. The kernel's own
USB reset is not enough on this adapter because the chip re-enumerates without
a working firmware session.

`scripts/recover-bt.sh` finds the RTL8822BE USB device, stops Bluetooth,
unbinds `btusb`, resets the parent xHCI PCI function, then unbinds and rebinds
the xHCI controller to force a clean USB enumeration. It restarts Bluetooth,
clears rfkill, waits for the controller to stabilize, and verifies the HCI
address before reporting success.

```bash
sudo ./scripts/recover-bt.sh
```

If the adapter has already vanished from `lsusb`, the script still resets the
parent xHCI controller and waits for the device to reappear. The parent xHCI
function is detected automatically. On the validated ASUS FX505DT it is
`0000:05:00.3`, which serves only the Bluetooth radio, so resetting it does not
disturb the webcam or audio controller. To force a specific controller:

```bash
sudo ./scripts/recover-bt.sh 0000:05:00.3
```

If the script times out or reports that the controller is still not healthy,
reboot; if a warm reboot does not help, do a cold boot.

### Automatic recovery watchdog

Install a systemd timer that checks the adapter every 30 seconds and runs the
recovery script automatically when it has actually failed:

```bash
sudo ./scripts/install-bt-watchdog.sh
```

The watchdog recovers when:

- `13d3:3537` is absent from USB and was enumerated earlier in this boot;
- the USB device is present but has no matching HCI device;
- the HCI device exists but its BD address is `00:00:00:00:00:00`.

A controller with a valid BD address is considered healthy even when Bluetooth
is powered off, so the watchdog does not override an intentional
`bluetoothctl power off` or `rfkill` block. Recovery attempts have a 60-second
cooldown.

Inspect it with:

```bash
/usr/local/sbin/bt-watchdog --check
journalctl -u bt-watchdog.service -b
systemctl list-timers bt-watchdog.timer
```

Remove it with:

```bash
sudo systemctl disable --now bt-watchdog.timer
sudo rm -f /etc/systemd/system/bt-watchdog.service \
           /etc/systemd/system/bt-watchdog.timer \
           /usr/local/sbin/bt-watchdog \
           /usr/local/sbin/recover-bt
sudo systemctl daemon-reload
```

When the device has vanished, the watchdog derives the parent xHCI from USB bus
1. On the validated ASUS FX505DT, bus 1 contains only the Bluetooth radio. On
different hardware, confirm that bus 1 has no other devices before using the
watchdog, or call `recover-bt` manually with the correct PCI address.

### Manual steps

When Bluetooth has already dropped and you need it back without rebooting:

1. Check `rfkill list`. If `hci0` is soft-blocked, run
   `sudo rfkill unblock bluetooth` and `bluetoothctl power on`.
2. Reconnect the HID device from `bluetoothctl`:
   ```bash
   bluetoothctl devices
   bluetoothctl connect <MAC>
   ```
3. If the adapter is still present in `lsusb`, try
   `sudo ./scripts/recover-bt.sh`.
4. If the adapter is gone from `lsusb`, power-cycle the laptop or the USB port.
5. Boot the last known-good kernel (`7.0.0-38` with `1.0`) for long sessions.
6. Disable autosuspend and Wi-Fi power saving as described above, then reboot.

Do not change `/etc/bluetooth` timeout values to work around this. The
`IdleTimeout`, supervision, page, and auto-connect settings were checked and
were not causal.

---

## Uninstall / rollback

```bash
sudo ./uninstall.sh
```

The script removes DKMS `1.4`, the managed `/etc/modprobe.d/btusb.conf`, and
reloads the distro `btusb`. It does not remove the optional rtw88/NetworkManager
mitigation files; remove those manually if desired:

```bash
sudo rm -f /etc/modprobe.d/rtw88.conf
sudo rm -f /etc/NetworkManager/conf.d/99-bluetooth-stability.conf
sudo update-grub
sudo systemctl restart NetworkManager
```

If `1.4` regresses and an older build is still registered:

```bash
dkms status | grep btusb-rtl8822be-fix
sudo dkms remove btusb-rtl8822be-fix/1.4 --all
sudo dkms install btusb-rtl8822be-fix/1.0 --all
sudo depmod -a
sudo modprobe -r btusb && sudo modprobe btusb
```

Use `1.0` for `7.0.0-30/34/38` if that is the last known-good build for your
kernel. The backup branch `backup/7.0.0-43-generic` points to the pre-`1.1`
commit for local recovery.

If `sudo modprobe -r btusb` hangs, inspect the process state with `ps`. A
process in `D` state cannot be killed with `kill -9`; reboot to clear the stuck
unload instead of retrying `modprobe` repeatedly.

---

## License

The patched source is derived from the Linux kernel
(`drivers/bluetooth/btusb.c`), licensed under GPL-2.0-only. See
[LICENSE](LICENSE).
