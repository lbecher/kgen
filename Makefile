# SPDX-License-Identifier: GPL-2.0-or-later
# Reproducible Linux 7.2 image builder for generic Amlogic S905X4 / SC2.

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ROOT := $(abspath $(CURDIR))
WORK := $(ROOT)/work
OUTPUT := $(ROOT)/output
KERNEL_VERSION := 7.2
KERNEL_RELEASE := 7.2.0
KERNEL_URL ?= https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-$(KERNEL_VERSION).tar.xz
KERNEL_SHA256 := f9fef3d14c0df53819026f4be74459835c2a0b0dcbf5b5bbd9ea19f0829402b3
TARBALL := $(WORK)/linux-$(KERNEL_VERSION).tar.xz
KERNEL_TREE := $(WORK)/linux-$(KERNEL_VERSION)
BUILD := $(WORK)/build
SOURCE_STAMP := $(KERNEL_TREE)/.sc2-patched

ARCH := arm64
CROSS_COMPILE ?= aarch64-linux-gnu-
JOBS ?= $(shell nproc)
CONFIG := $(ROOT)/config/s905x4-sc2.config
PATCHES := $(sort $(wildcard $(ROOT)/patches/*.patch))

ROOTFS_IMAGE ?= docker.io/opensuse/tumbleweed:latest
ROOTFS := $(WORK)/rootfs
BOOT := $(WORK)/boot
DEVMFC_IMAGE ?= /home/luiz/Downloads/Devmfc_Debian-Trixie_6.18.38-meson64_Minimal-26.07.05.img
IMAGE := $(OUTPUT)/s905x4-sc2-opensuse-tumbleweed-$(KERNEL_RELEASE).img

# devmfc layout. The first 16 MiB (Amlogic bootstrap + MBR) is preserved.
BOOT_START := 32768
ROOT_OFFSET := 285212672
BOOT_OFFSET := 16777216
BOOT_BLOCKS := 262144
ROOT_BLOCKS := 791552

.DEFAULT_GOAL := image
.PHONY: all help check-host download prepare config kernel packages rootfs boot image verify clean distclean

all: image

help:
	@echo "make image: download, patch, build, package, and create the bootable image"
	@echo "make packages | rootfs | verify | clean"
	@echo "Overrides: CROSS_COMPILE=..., JOBS=..., DEVMFC_IMAGE=/path/reference.img"

check-host:
	@for tool in curl tar patch make $(CROSS_COMPILE)gcc rpmbuild rpm2cpio cpio podman /sbin/mkfs.vfat /sbin/mkfs.ext4 /usr/sbin/sfdisk; do \
		command -v "$$tool" >/dev/null 2>&1 || { echo "missing host tool: $$tool" >&2; exit 1; }; \
	done
	@test -f $(CONFIG) && test -n "$(PATCHES)"

$(TARBALL): | check-host
	@mkdir -p $(WORK)
	# kernel.org occasionally resets long HTTP/2 transfers.  HTTP/1.1 plus
	# --continue-at resumes the existing .tmp file safely on the next make.
	curl --fail --location --http1.1 --retry 10 --retry-all-errors --retry-delay 2 --continue-at - --output $@.tmp $(KERNEL_URL)
	echo "$(KERNEL_SHA256)  $@.tmp" | sha256sum --check --status
	mv $@.tmp $@

download: $(TARBALL)

$(SOURCE_STAMP): $(TARBALL) $(PATCHES)
	@mkdir -p $(WORK)
	rm -rf $(KERNEL_TREE) $(BUILD)
	tar -xf $(TARBALL) -C $(WORK)
	@for patch_file in $(PATCHES); do \
		echo "Applying $$(basename $$patch_file)"; \
		patch --batch --forward -d $(KERNEL_TREE) -p1 < "$$patch_file"; \
	done
	touch $@

prepare: $(SOURCE_STAMP)

$(BUILD)/.config: $(SOURCE_STAMP) $(CONFIG)
	@mkdir -p $(BUILD)
	cp $(CONFIG) $@
	$(MAKE) -C $(KERNEL_TREE) O=$(BUILD) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) olddefconfig

config: $(BUILD)/.config

kernel: $(BUILD)/.config
	$(MAKE) -C $(KERNEL_TREE) O=$(BUILD) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) -j$(JOBS) Image Image.gz modules amlogic/meson-sc2-s905x4-ah212.dtb

packages: kernel
	$(MAKE) -C $(KERNEL_TREE) O=$(BUILD) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) -j$(JOBS) binrpm-pkg

rootfs: packages
	rm -rf $(ROOTFS)
	mkdir -p $(ROOTFS)
	podman pull --arch arm64 $(ROOTFS_IMAGE)
	@container_id="$$(podman create --arch arm64 $(ROOTFS_IMAGE))"; \
		podman export "$$container_id" | tar -xpf - -C $(ROOTFS); \
		podman rm "$$container_id" >/dev/null
	@kernel_rpm="$$(find $(BUILD)/rpmbuild/RPMS -type f -name 'kernel-[0-9]*.aarch64.rpm' ! -name '*debug*' -print -quit)"; \
		headers_rpm="$$(find $(BUILD)/rpmbuild/RPMS -type f -name 'kernel-headers-[0-9]*.aarch64.rpm' -print -quit)"; \
		test -n "$$kernel_rpm" && test -n "$$headers_rpm"; \
		rpm2cpio "$$kernel_rpm" | (cd $(ROOTFS) && cpio -idm --quiet); \
		rpm2cpio "$$headers_rpm" | (cd $(ROOTFS) && cpio -idm --quiet)

boot: kernel
	rm -rf $(BOOT)
	mkdir -p $(BOOT)/box-config $(BOOT)/dtb-$(KERNEL_RELEASE)/amlogic
	cp $(ROOT)/assets/aml_autoscript $(ROOT)/assets/boot.scr $(ROOT)/assets/bootscript $(BOOT)/
	gzip -dc $(BUILD)/arch/arm64/boot/Image.gz > $(BOOT)/Image-$(KERNEL_RELEASE)
	cp $(BUILD)/arch/arm64/boot/dts/amlogic/meson-sc2-s905x4-ah212.dtb $(BOOT)/dtb-$(KERNEL_RELEASE)/amlogic/
	cp $(BUILD)/System.map $(BOOT)/System.map-$(KERNEL_RELEASE)
	cp $(BUILD)/.config $(BOOT)/config-$(KERNEL_RELEASE)
	cp $(ROOT)/boot/boot.config $(BOOT)/boot.config
	cp $(ROOT)/boot/box-s905x4_generic.config $(BOOT)/box-config/

$(IMAGE): boot rootfs
	@test -r $(DEVMFC_IMAGE) || { echo "devmfc reference image not readable: $(DEVMFC_IMAGE)" >&2; exit 1; }
	@mkdir -p $(OUTPUT)
	cp --reflink=auto $(DEVMFC_IMAGE) $@
	/sbin/mkfs.vfat -F 32 -n BOOT --offset=$(BOOT_START) $@ $(BOOT_BLOCKS)
	@podman run --rm -v $(ROOT):/kgen:Z docker.io/library/debian:trixie sh -ec '\
		apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq mtools >/dev/null; \
		mcopy -i /kgen/output/$$(basename $@)@@$(BOOT_OFFSET) -s /kgen/work/boot/* ::/'
	podman unshare /sbin/mkfs.ext4 -F -L ROOTFS -m 0 -d $(ROOTFS) -E offset=$(ROOT_OFFSET) $@ $(ROOT_BLOCKS)

image: $(IMAGE)

verify: $(IMAGE)
	/usr/sbin/sfdisk -l $(IMAGE)
	cmp -n $(BOOT_OFFSET) $(DEVMFC_IMAGE) $(IMAGE)
	@podman run --rm -v $(ROOT):/kgen:Z docker.io/library/debian:trixie sh -ec '\
		apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq mtools >/dev/null; \
		mdir -i /kgen/output/$$(basename $(IMAGE))@@$(BOOT_OFFSET) ::; \
		mdir -i /kgen/output/$$(basename $(IMAGE))@@$(BOOT_OFFSET) ::/dtb-$(KERNEL_RELEASE)/amlogic'

clean:
	rm -rf $(WORK) $(OUTPUT)

distclean: clean
