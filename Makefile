# Out-of-tree build for the patched btusb driver.
# Works standalone (`make`) and under DKMS (`make KVER=<kernel> modules`).
#
# Version 1.4 deliberately fetches the Bluetooth sources from the upstream
# linux-stable branch for the running kernel series, then restores the missing
# RTL8822BE OEM USB IDs via files/rtl8822be-oem-ids.patch.
#
# The Ubuntu HWE btusb source for 7.0.0-43 contains reset/remote-wakeup commits
# that are not present in upstream linux-7.0.y. Building against that source
# made this adapter drop off the USB bus within minutes, so 1.4 uses the stable
# source that matched the last known-good behaviour.

KVER   ?= $(shell uname -r)
KDIR   := /lib/modules/$(KVER)/build
CURDIR ?= $(shell pwd)

# linux-stable raw source base (plain files by branch/tag)
STABLE ?= https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain

SRCS  := btusb.c btintel.h btbcm.h btrtl.h btmtk.h
STAMP := .sources-prepared

obj-m := btusb.o

.PHONY: all modules prepare fetch apply-patch clean

all: modules

modules:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

$(SRCS): $(STAMP)
	@test -f $@ || { echo "ERROR: $@ missing"; exit 1; }

prepare: $(STAMP)

# Fetch pristine sources for this kernel series, then restore the IDs.
$(STAMP): files/rtl8822be-oem-ids.patch
	@set -e; \
	rel=$$( $(MAKE) --no-print-directory -s -C $(KDIR) kernelversion ); \
	maj=$$( echo "$$rel" | cut -d. -f1 ); \
	min=$$( echo "$$rel" | cut -d. -f2 ); \
	branch="linux-$${maj}.$${min}.y"; \
	echo "==> Kernel release: $$rel -> fetching sources for branch $$branch"; \
	for f in $(SRCS); do \
		echo "    downloading drivers/bluetooth/$$f"; \
		curl -fsSL "$(STABLE)/drivers/bluetooth/$$f?h=$$branch" -o "$$f" || \
		wget -qO "$$f" "$(STABLE)/drivers/bluetooth/$$f?h=$$branch"; \
	done; \
	if grep -q 'USB_DEVICE(0x13d3, 0x3537)' btusb.c; then \
		echo "==> RTL8822BE OEM IDs already present upstream; nothing to patch."; \
	else \
		echo "==> Restoring missing RTL8822BE OEM USB IDs"; \
		patch --forward --silent -p3 < files/rtl8822be-oem-ids.patch; \
	fi; \
	grep -q 'USB_DEVICE(0x13d3, 0x3537)' btusb.c || { \
		echo "ERROR: patch did not apply - upstream table may have changed."; exit 1; }; \
	touch $@

clean:
	-$(MAKE) -C $(KDIR) M=$(CURDIR) clean 2>/dev/null
	rm -f *.o *.ko *.mod *.mod.c .*.cmd Module.symvers modules.order
	rm -f $(SRCS) $(STAMP) .source-ref .btusb.c.fetch
	rm -f *.orig *.rej
	rm -rf .tmp_versions
