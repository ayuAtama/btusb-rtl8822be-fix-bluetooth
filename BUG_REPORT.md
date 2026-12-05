# Bug report draft - copy into kernel Bugzilla

URL: https://bugzilla.kernel.org/enter_bug.cgi?product=Drivers
Component: Bluetooth
Severity: normal
Hardware: All (seen on x86-64, ASUS FX505DT)
Kernel version: 6.x and 7.x (all tested; IDs missing since at least v6.6)

---

Subject: btusb missing all RTL8822BE OEM USB IDs -> no firmware download,
HCI init fails with "Opcode 0x0c77 failed: -56"

Body:

My ASUS FX505DT has an IMC Networks RTL8822BE combo card whose Bluetooth
side enumerates as USB 13d3:3537 ("IMC Networks Bluetooth Radio").
Bluetooth never works on stock kernels: bluetoothd reports "No default
controller available" and dmesg shows:

    Bluetooth: hci0: Opcode 0x0c77 failed: -56

Root cause: drivers/bluetooth/btusb.c contains BTUSB_REALTEK entries for
many Realtek cards but NONE of the RTL8822BE OEM IDs documented in the
vendor INF (13d3:3526/3531/3536/3537/3545, 04ca:4004, 04c5:15d7,
0b05:185c/1865, 0bda:b023/b822). Verified absent in v6.6 through master.

The device therefore matches only the generic USB class entry, so the
BTUSB_REALTEK path is skipped and btrtl firmware download never happens.
The chip runs from ROM, which advertises Sync Train support (LMP feature)
but rejects HCI_OP_READ_SYNC_TRAIN_PARAMS (0x0c77) with "Unknown Command"
(-> -EBADRQC), and hci_init aborts, leaving the adapter DOWN forever.

After adding the missing entries with .driver_info = BTUSB_REALTEK |
BTUSB_WIDEBAND_SPEECH, btrtl loads rtl_bt/rtl8822b_fw.bin +
rtl8822b_config.bin and the adapter works immediately:

    Bluetooth: hci0: RTL: examining hci_ver=07 ... lmp_subver=8822
    Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
    Bluetooth: hci0: RTL: fw version 0xab6b705c

Suggested fix (tested): restore these entries to the ID table next to the
existing 8822BE/8822CE block:

	{ USB_DEVICE(0x13d3, 0x3526), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x13d3, 0x3531), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x13d3, 0x3536), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x13d3, 0x3537), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x13d3, 0x3545), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x04ca, 0x4004), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x04c5, 0x15d7), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x0b05, 0x185c), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x0b05, 0x1865), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x0bda, 0xb023), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },
	{ USB_DEVICE(0x0bda, 0xb822), .driver_info = BTUSB_REALTEK |
						     BTUSB_WIDEBAND_SPEECH },

---

## Secondary regression on 7.0.0-43-generic

After the IDs are restored, the adapter can initialize and then disconnect.
This is a separate issue from the missing IDs and is documented here because
the same hardware is involved.

### Good vs bad kernel

- Good kernel: 7.0.0-38-generic
- Bad kernel: 7.0.0-43-generic
- Working out-of-tree build on 7.0.0-38: btusb-rtl8822be-fix/1.0, built from
  the upstream linux-7.0.y stable source plus the OEM ID patch.

Initial firmware load succeeds on 7.0.0-43-generic:

    Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
    Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_config.bin
    Bluetooth: hci0: RTL: cfg_sz 14, total sz 20270
    Bluetooth: hci0: RTL: fw version 0xab6b705c

Failure after a short working period, often after a Bluetooth device connects
or after S3 suspend/resume:

    usb 1-4: USB disconnect, device number 4
    Bluetooth: hci0: RTL: RTL: Read reg16 failed (-19)
    Bluetooth: hci0: unexpected event for opcode 0xfc61
    Bluetooth: hci0: RTL: download fw command failed (-71)
    device descriptor read/64, error -71
    Bluetooth: hci0: Opcode 0x0c77 failed: -56
    No default controller available

### Source differences

Exact-source comparison between Ubuntu 7.0.0-38 and 7.0.0-43 shows relevant
changes in drivers/bluetooth/btusb.c, drivers/bluetooth/btrtl.c,
net/bluetooth/hci_core.c, net/bluetooth/hci_sync.c, net/bluetooth/hci_conn.c,
include/net/bluetooth/hci.h, and include/net/bluetooth/hci_core.h.

The Ubuntu 7.0.0-43 btusb.c contains reset/wakeup commits that are absent from
upstream linux-7.0.y, including:

- BTUSB_RESET tracking
- BTUSB_WAKEUP_BROKEN for selected adapters
- autosuspend get/put balancing in the reset path
- a btusb_suspend() -EBUSY wakeup workaround

### Version tests

1.1 - exact Ubuntu HWE ref selected from /proc/version_signature, plus the OEM
ID patch. On 7.0.0-43 the adapter dropped after a few minutes.

1.2 - 1.1 plus a Ryzen wakeup quirk for the RTL8822BE OEM IDs: set
BTUSB_WAKEUP_BROKEN and disabled USB wakeup capability for direct root-hub
children. The adapter still dropped during normal use, so the wakeup path was
not the whole cause.

1.3 - exact Ubuntu applied/7.0.0-43.43_24.04.1 source plus the OEM ID patch and
enable_autosuspend=0. Firmware initialized, then the USB device vanished after
roughly three minutes and re-enumerated with error -71. Rejected.

1.4 - upstream linux-7.0.y source plus the OEM ID patch and
enable_autosuspend=0. This was the best result on 7.0.0-43: the adapter stayed
up for roughly 20-34 minutes instead of 3 minutes, then sometimes reset.

Validated 1.4 module on 7.0.0-43-generic:

    vermagic: 7.0.0-43-generic
    srcversion: 3F30B743BB862902A69938C

### Remaining coexistence evidence

After 1.4, one reset was preceded by:

    rtw88_8822be 0000:04:00.0: coex request time out
    usb 1-4: USB disconnect, device number 2

The Wi-Fi half also logged:

    rtw88_8822be 0000:04:00.0: firmware failed to leave lps state

This points at RTL8822B firmware, xHCI, or Wi-Fi/Bluetooth coexistence rather
than only the out-of-tree btusb source. Power-management mitigations were
tested:

- options rtw88_core disable_lps_deep=Y
- options rtw88_pci disable_aspm=Y
- usbcore.autosuspend=-1 and pcie_aspm=off on the kernel command line
- runtime PM disabled for the BT xHCI and Wi-Fi PCI devices
- NetworkManager wifi.powersave=2 and iw power_save off

In testing these reduced symptoms but did not eliminate a later reset. The
adapter still occasionally required manual reconnection with an internal
keyboard/mouse.

### rfkill soft block

Separately, a login-time soft block can look like a driver failure. After a
reboot with 1.2/1.4 installed, the adapter was present but BlueZ reported
Powered: no:

    1: hci0: Bluetooth
        Soft blocked: yes
        Hard blocked: no

bluetoothctl power on failed with org.bluez.Error.Failed until:

    sudo rfkill unblock bluetooth
    bluetoothctl power on

After unblocking and powering on, the controller works. This state should be
checked before attributing a no-auto-connect symptom to the driver.

### Bluetooth timeout configuration

User Bluetooth timeout configuration was checked and is not causal. In
/etc/bluetooth/input.conf, IdleTimeout=0 is the documented default for no idle
timeout. In /etc/bluetooth/main.conf, the discoverable/pairable, supervision,
page, temporary, auto-connect, and resume-delay timeout entries were commented
out, and AutoEnable=true was already the default.

### Current recommendation

- Use btusb-rtl8822be-fix/1.4 on 7.0.0-43-generic.
- Keep 7.0.0-38-generic with 1.0 installed as the reliable fallback.
- Treat the remaining resets as unresolved; they may need a distro/upstream
  kernel, rtw88, or firmware fix rather than another btusb patch.

Attachments: full sudo dmesg from good and bad kernels, lsusb -v -d 13d3:3537,
journalctl -b -k from the 1.1, 1.2, 1.3, and 1.4 tests, and the source diff of
btusb.c between Ubuntu 7.0.0-38/43 and upstream linux-7.0.y.

---

Tip: also CC linux-bluetooth@vger.kernel.org (git send-email style patch
to bluetooth-devel works even better than Bugzilla alone).
