# Bug report draft — copy into kernel Bugzilla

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

7.0.0-43 regression evidence:
- Good kernel: `7.0.0-38-generic`
- Bad kernel: `7.0.0-43-generic`
- DKMS module from the original repo build: `btusb-rtl8822be-fix/1.0`,
  with `btusb.c` generated from the moving `linux-7.0.y` branch instead of the
  exact Ubuntu HWE source.
- Initial firmware load succeeds on `7.0.0-43-generic`:

```text
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_fw.bin
Bluetooth: hci0: RTL: loading rtl_bt/rtl8822b_config.bin
Bluetooth: hci0: RTL: cfg_sz 14, total sz 20270
Bluetooth: hci0: RTL: fw version 0xab6b705c
```

- Failure after a short working period, often after a Bluetooth device connects
  or after S3 suspend/resume:

```text
usb 1-4: USB disconnect, device number 4
Bluetooth: hci0: RTL: RTL: Read reg16 failed (-19)
Bluetooth: hci0: unexpected event for opcode 0xfc61
Bluetooth: hci0: RTL: download fw command failed (-71)
device descriptor read/64, error -71
Bluetooth: hci0: Opcode 0x0c77 failed: -56
No default controller available
```

- Live `1.1` test on `7.0.0-43-generic` reproduced the failure specifically on
  resume:

```text
PM: suspend entry (deep)
PM: Waking up from system sleep state S3
usb 1-4: reset full-speed USB device number 3 using xhci_hcd
usb 1-4: device descriptor read/64, error -71
usb 1-4: device not accepting address 3, error -71
usb usb1-port4: attempt power cycle
usb usb1-port4: unable to enumerate USB device
```

- Exact-source comparison between Ubuntu `7.0.0-38` and `7.0.0-43` shows
  relevant changes in `drivers/bluetooth/btusb.c`, `drivers/bluetooth/btrtl.c`,
  `net/bluetooth/hci_core.c`, `net/bluetooth/hci_sync.c`,
  `net/bluetooth/hci_conn.c`, `include/net/bluetooth/hci.h` and
  `include/net/bluetooth/hci_core.h`.
- Fix in `btusb-rtl8822be-fix/1.1`: build from the exact Ubuntu HWE git source
  selected from `/proc/version_signature` instead of the moving upstream stable
  branch, then apply the USB ID patch to that source.
- Fix in `btusb-rtl8822be-fix/1.2`: set `BTUSB_WAKEUP_BROKEN` and disable USB
  wakeup capability for the restored RTL8822BE OEM IDs when the adapter is a
  direct child of a Ryzen root hub, matching the quirk Ubuntu `7.0.0-43` added
  for MediaTek adapters with the same power-cycle-only failure mode.

Attachments: full `sudo dmesg`, `lsusb -v -d 13d3:3537` output.

---

Tip: also CC linux-bluetooth@vger.kernel.org (git send-email style patch
to bluetooth-devel works even better than Bugzilla alone).
