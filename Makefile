# Out-of-tree build for the patched btusb driver.
# Works standalone (`make`) and under DKMS (`make KVER=<kernel> modules`).
#
# On first build it downloads the Bluetooth sources for the exact running
# kernel from the distro git tree (Ubuntu HWE first), then restores the missing
# RTL8822BE OEM USB IDs via files/rtl8822be-oem-ids.patch.

KVER   ?= $(shell uname -r)
KDIR   := /lib/modules/$(KVER)/build
CURDIR ?= $(shell pwd)

STABLE ?= https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain
UBUNTU_GIT ?= https://git.launchpad.net/ubuntu/+source/linux-hwe-7.0/plain
BTUSB_SOURCE_BASE ?=
BTUSB_SOURCE_REF ?=

SRCS  := btusb.c btintel.h btbcm.h btrtl.h btmtk.h
PATCHES := files/rtl8822be-oem-ids.patch files/rtl8822be-ryzen-wakeup.patch
STAMP := .sources-prepared
SOURCE_INFO := .source-ref

obj-m := btusb.o

.PHONY: all modules prepare fetch apply-patch clean

all: modules

modules:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

$(SRCS): $(STAMP)
	@test -f $@ || { echo "ERROR: $@ missing"; exit 1; }

prepare: $(STAMP)

$(STAMP): $(PATCHES)
	@set -e; \
	rel=$$( $(MAKE) --no-print-directory -s -C $(KDIR) kernelversion ); \
	maj=$$( echo "$$rel" | cut -d. -f1 ); \
	min=$$( echo "$$rel" | cut -d. -f2 ); \
	branch="linux-$${maj}.$${min}.y"; \
	fetch() { curl -fsSL "$$1" -o "$$2" || wget -qO "$$2" "$$1"; }; \
	if [ -n "$(BTUSB_SOURCE_REF)" ]; then \
		refs="$(BTUSB_SOURCE_REF)"; \
		if [ -n "$(BTUSB_SOURCE_BASE)" ]; then \
			base="$(BTUSB_SOURCE_BASE)"; \
		else \
			base="$(UBUNTU_GIT)"; \
		fi; \
	elif [ -r /proc/version_signature ] && grep -q '^Ubuntu ' /proc/version_signature; then \
		ver=$$( awk '{print $$2}' /proc/version_signature | sed 's/-generic$$//; s/~/_/g' ); \
		refs="refs/tags/applied/$${ver} applied/ubuntu/noble-security applied/ubuntu/noble-updates"; \
		base="$(UBUNTU_GIT)"; \
	else \
		refs="$${branch}"; \
		base="$(STABLE)"; \
	fi; \
	echo "==> Kernel release: $$rel"; \
	echo "==> Source base: $$base"; \
	sel=""; \
	for ref in $$refs; do \
		echo "==> Trying source ref: $$ref"; \
		if fetch "$$base/drivers/bluetooth/btusb.c?h=$$ref" ".btusb.c.fetch"; then \
			sel="$$ref"; \
			mv -f ".btusb.c.fetch" btusb.c; \
			break; \
		fi; \
	done; \
	[ -n "$$sel" ] || { echo "ERROR: could not fetch btusb.c"; exit 1; }; \
	echo "==> Using Bluetooth source ref: $$sel"; \
	for f in $(filter-out btusb.c,$(SRCS)); do \
		echo "    downloading drivers/bluetooth/$$f"; \
		fetch "$$base/drivers/bluetooth/$$f?h=$$sel" "$$f" || { echo "ERROR: failed to download $$f"; exit 1; }; \
	done; \
	printf '%s|%s\n' "$$base" "$$sel" > "$(SOURCE_INFO)"; \
	rm -f ".btusb.c.fetch"; \
	if grep -q 'USB_DEVICE(0x13d3, 0x3537)' btusb.c; then \
		echo "==> RTL8822BE OEM IDs already present upstream; ID patch skipped."; \
	else \
		echo "==> Restoring missing RTL8822BE OEM USB IDs"; \
		patch --forward --silent -p3 --fuzz=3 < files/rtl8822be-oem-ids.patch; \
	fi; \
	echo "==> Applying RTL8822BE Ryzen remote-wakeup quirk"; \
	patch --forward --silent -p3 --fuzz=3 < files/rtl8822be-ryzen-wakeup.patch; \
	grep -q 'USB_DEVICE(0x13d3, 0x3537)' btusb.c || { \
		echo "ERROR: patch did not apply — upstream table may have changed."; exit 1; }; \
	touch $@

clean:
	-$(MAKE) -C $(KDIR) M=$(CURDIR) clean 2>/dev/null
	rm -f *.o *.ko *.mod *.mod.c .*.cmd Module.symvers modules.order
	rm -f $(SRCS) $(STAMP) $(SOURCE_INFO) .btusb.c.fetch
	rm -f *.orig *.rej
	rm -rf .tmp_versions
