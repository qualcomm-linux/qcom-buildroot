################################################################################
# monaco.mk: build system for the Arduino VENTUNO Q (Qualcomm QCS8275, Monaco)
#
# Produces two independent boot artifacts:
#
#   EFI path  (default):
#     monaco/output/efi.bin      FAT image containing uki.efi (UKI)
#
#   Boot-image path:
#     monaco/output/tz.mbn       TF-A BL2 with a SWIV segment and a QTI
#                                signature (sign-bl2, QTI remote signing);
#                                without access to it, a QTI-signed tz.mbn
#                                goes in monaco/input/
#     monaco/output/uefi.elf     FIP image (BL31 + OP-TEE + U-Boot)
#
#   With TZ_IMAGE=u-boot-spl, U-Boot SPL takes the place of BL2:
#     monaco/output/u-boot-spl.mbn  U-Boot SPL with a SWIV segment and a QTI
#                                signature (sign-spl), or monaco/input/
#     monaco/output/uefi.elf     FIT image (BL31 + OP-TEE + U-Boot)
#
# Boot sequence: XBL -> TF-A BL2 (or U-Boot SPL) -> TF-A BL31 -> OP-TEE OS
#                -> U-Boot -> Linux
# XBL loads BL2 from the tz partition into pIMEM and uefi.elf from the uefi
# partition to DDR at 0xaf000000. BL31 runs natively, without QTISECLIB.
# Linux runs at EL2 and starts the ADSP, CDSP and GPDSP0 through the OP-TEE
# PAS service.
#
# XBL authenticates the TZ image with the QTI authenticator even when secure
# boot is disabled, so a qtestsign signature is not accepted for tz.mbn.
# sign-bl2 signs BL2 through the QTI remote signing service (CASS); without
# access to it, place a signed tz.mbn in monaco/input/ (see its README.md).
#
# The VENTUNO Q boots from eMMC. The flash targets write only the tz, uefi
# and efi partitions, so XBL and the rest of the stock boot firmware stay in
# place.
#
# Main targets
# -----------------------------------------------------------------------------
#   all            Build OP-TEE OS, U-Boot, TF-A, Linux, Buildroot, and efi.bin
#   clean          Clean all components
#
#   uki            (Re)build the UKI FAT image from Linux + Buildroot initramfs
#   bootimage      Build uefi.elf (FIP) and tz.mbn (BL2 signed by sign-bl2)
#                  via optee-os, u-boot, tfa
#
#   optee-os       Build OP-TEE OS
#   u-boot         Build U-Boot
#   tfa            Build TF-A FIP + BL2, wrap the FIP into uefi.elf, then sign
#                  BL2 into tz.mbn when CASS_CAPABILITY is set
#   qtestsign-fetch  Clone qtestsign (auto-invoked by tfa)
#   sign-bl2       Add the SWIV segment to BL2 and sign it into tz.mbn (QTI
#                  remote signing)
#   u-boot-spl     Build U-Boot SPL (TZ_IMAGE=u-boot-spl, auto-invoked by tfa)
#   sign-spl       Add the SWIV segment to U-Boot SPL and sign it into
#                  u-boot-spl.mbn (QTI remote signing)
#   linux          Build the kernel and the board DTB (base DTB + EL2 overlay)
#   linux-defconfig Configure the kernel (auto-invoked by linux if needed)
#   buildroot      Build the root filesystem (via common.mk)
#   verify-blobs   Verify the staged DSP and GPU firmware and the FastRPC
#                  runtime against monaco/dsp-firmware.sha256 (a prereq of
#                  buildroot)
#
#   fetch-blobs    Download the eMMC firehose and the eMMC partition layout
#                  (no Yocto build)
#   yocto          Clone meta-qcom-arduino and build the ventuno-q BSP image
#                  via kas
#   flash-bootimage   Flash tz.mbn + uefi.elf via QDL (checks input/ -> yocto -> blobs)
#   flash-uki      Flash the updated efi.bin via QDL (checks input/ -> yocto -> blobs)
#   flash-yocto    Flash the complete unmodified Yocto release image via QDL
#   flash-lava     Package a combined loader + kernel tarball and flash a remote
#                  lab board via LAVA (the counterpart of flash-bootimage+flash-uki)
#   flash-lava-yocto  Package the COMPLETE Yocto release for LAVA (counterpart of
#                  flash-yocto; includes rootfs.img)
#   flash-lava-test   Flash a lab board via LAVA and run monaco/lava/test-plan
#   *-clean        Per-component clean targets
#
# Configurable variables (override on the command line or in the environment)
# -----------------------------------------------------------------------------
#   LINUX_DEFCONFIG       Kernel defconfig to apply (default: defconfig)
#   U-BOOT_CONFIG         U-Boot defconfig (default: qcom_defconfig)
#   U_BOOT_DEVICE_TREE    U-Boot device tree (default: qcom/monaco-arduino-monza)
#   TZ_IMAGE              TZ image: bl2 (default) or u-boot-spl; pass the same
#                         value to the build and the flash targets
#   TF_A_FLAGS            Flags passed to the TF-A make invocation
#   LINUX_CMDLINE         Kernel command line embedded in the UKI
#   EFI_BIN_SIZE          Size of the generated FAT32 image (default: 512M)
#   TZ_PROFILE, CASS_CAPABILITY, QTI_SIGN_SERVER_URL, QTI_SIGN_SERVER_PORT
#                         QTI remote signing (sign-bl2)
################################################################################

################################################################################
# Platform
################################################################################
PLATFORM            = monaco
OPTEE_OS_PLATFORM   = qcom-monaco

################################################################################
# Compilation settings
# All worlds are AArch64-only on this platform.
################################################################################
override COMPILE_NS_USER   := 64
override COMPILE_NS_KERNEL := 64
override COMPILE_S_USER    := 64
override COMPILE_S_KERNEL  := 64

################################################################################
# OP-TEE OS settings
################################################################################
# Info level, so OP-TEE prints its version at boot. Set before the common.mk
# include so its ?= default (3, DEBUG) does not win.
CFG_TEE_CORE_LOG_LEVEL ?= 2

################################################################################
# Buildroot package selection
################################################################################
BR2_TARGET_GENERIC_GETTY_PORT := ttyMSM0

# QRTR userspace and the FastRPC daemon, started by the monaco/overlay init
# scripts: qrtr-ns registers the DSP protection domains, tqftpserv serves the
# DSP runtime from the apps rootfs, adsprpcd/cdsprpcd/gdsprpcd serve the
# FastRPC clients. Without them the DSP user PDs never come up.
BR2_PACKAGE_QRTR_EXT            = y
BR2_PACKAGE_TQFTPSERV_EXT       = y
BR2_PACKAGE_FASTRPC_EXT         = y

# Root filesystem: compressed CPIO for use as initramfs
BR2_TARGET_GENERIC_ISSUE       = "OP-TEE embedded distrib for $(PLATFORM)"
BR2_TARGET_ROOTFS_CPIO         = y
BR2_TARGET_ROOTFS_CPIO_GZIP    = y

# OP-TEE OS, TF-A, U-Boot and Linux are built outside of Buildroot; the
# OP-TEE client, xtest and examples come from the br-ext packages.
BR2_LINUX_KERNEL                = n
# Overlay: the init scripts plus the firmware and DSP runtime staged by the
# linux-firmware and dsp-runtime targets (see below). No kernel modules:
# linux-defconfig sets CONFIG_MODULES=n.
BR2_ROOTFS_OVERLAY              = $(OVERLAY_DIR)
BR2_TARGET_ARM_TRUSTED_FIRMWARE = n
BR2_TARGET_OPTEE_OS             = n
BR2_TARGET_UBOOT                = n
BR2_PACKAGE_OPTEE_CLIENT        = n
BR2_PACKAGE_OPTEE_TEST          = n
BR2_PACKAGE_OPTEE_EXAMPLES      = n
BR2_PACKAGE_OPTEE_BENCHMARK     = n

# ALSA tools to route and play audio through the ADSP sound card.
BR2_PACKAGE_ALSA_UTILS          = y
BR2_PACKAGE_ALSA_UTILS_APLAY    = y
BR2_PACKAGE_ALSA_UTILS_AMIXER   = y

################################################################################
# Paths to repositories and tooling
################################################################################
TF_A_PATH        ?= $(ROOT)/arm-trusted-firmware
U-BOOT_PATH      ?= $(ROOT)/u-boot
U-BOOT-SPL_PATH  ?= $(ROOT)/u-boot-spl
LINUX_PATH       ?= $(ROOT)/linux

include common.mk
include toolchain.mk
include qcom/test.mk

# common.mk passes CFG_IN_TREE_EARLY_TAS to OP-TEE on the make command line,
# which turns the Monaco target.mk's '+= qcom_pas/...' into a no-op. Append
# the qcom_pas PAS TA here (after the include) so it is embedded as an early TA
# and advertised on the TEE bus; qcom_pas_tee (Linux) only binds when that TA
# (cff7d191) is enumerated, and the ADSP, CDSP and GP-DSP0 remoteprocs stay in
# deferred probe without it.
CFG_IN_TREE_EARLY_TAS += qcom_pas/cff7d191-7ca0-4784-af13-48223b9a4fbe

# Buildroot rejects PATH entries containing spaces (Windows paths from WSL).
export PATH := $(shell echo "$$PATH" | tr ':' '\n' | grep -v ' ' | tr '\n' ':' | sed 's/:$$//')

################################################################################
# Top-level targets
################################################################################
.PHONY: all clean

all: optee-os u-boot tfa linux buildroot uki

clean: tfa-clean optee-os-clean u-boot-clean linux-clean buildroot-clean \
	$(if $(filter u-boot-spl,$(TZ_IMAGE)),u-boot-spl-clean)

.PHONY: help
help:
	@echo "Arduino VENTUNO Q (Qualcomm QCS8275, Monaco) build system"
	@echo ""
	@echo "Output targets  (write files to monaco/output/)"
	@echo "  make uki"
	@echo "    Intermediate: linux, buildroot"
	@echo "    Produces:     monaco/output/efi.bin  - FAT32 image with UKI (EFI boot path)"
	@echo ""
	@echo "  make bootimage"
	@echo "    Intermediate: optee-os, u-boot, tfa"
	@echo "    Produces:     monaco/output/uefi.elf - FIP image (BL31 + OP-TEE + U-Boot) at 0xaf000000"
	@echo "                  monaco/output/tz.mbn   - BL2 with a QTI signature (when CASS_CAPABILITY is set)"
	@echo ""
	@echo "Top-level targets"
	@echo "  all            Build OP-TEE OS, U-Boot, TF-A, Linux, Buildroot, efi.bin"
	@echo "  clean          Clean all components"
	@echo ""
	@echo "Component targets"
	@echo "  optee-os       Build OP-TEE OS"
	@echo "  u-boot         Build U-Boot (\$$(U-BOOT_CONFIG) + tfa-optee.config + arduino-ventuno-q.config)"
	@echo "  tfa            Build TF-A FIP + BL2, wrap the FIP into uefi.elf, sign BL2 into tz.mbn"
	@echo "  qtestsign-fetch  Clone qtestsign (signs uefi.elf, auto-invoked by tfa)"
	@echo "  sign-bl2       Add the SWIV segment to BL2 and sign it into tz.mbn (QTI remote signing)"
	@echo "  u-boot-spl     Build U-Boot SPL (TZ_IMAGE=u-boot-spl, auto-invoked by tfa)"
	@echo "  sign-spl       Add the SWIV segment to U-Boot SPL and sign it into u-boot-spl.mbn"
	@echo "  linux          Build the kernel + the board DTB (runs linux-defconfig if .config is absent)"
	@echo "  linux-defconfig  Apply \$$(LINUX_DEFCONFIG) and the monaco config (TEE/OP-TEE/PAS/KVM, MODULES=n)"
	@echo "  buildroot      Build the root filesystem"
	@echo "  verify-blobs   Verify the staged firmware and DSP runtime (monaco/dsp-firmware.sha256)"
	@echo "  uki            Rebuild Buildroot rootfs + kernel, build UKI, write monaco/output/efi.bin"
	@echo ""
	@echo "Boot-image targets"
	@echo "  bootimage      Build uefi.elf (FIP) + tz.mbn (BL2 signed by sign-bl2)"
	@echo ""
	@echo "Flash targets (eMMC; the board in EDL mode)"
	@echo "  flash-bootimage  Flash tz.mbn + uefi.elf via QDL to tz_a/tz_b and uefi_a/uefi_b"
	@echo "                 The firehose is auto-copied from the Yocto flash directory if present,"
	@echo "                 otherwise run 'make fetch-blobs' or copy it manually to monaco/input/"
	@echo "  flash-uki      Flash efi.bin via QDL to the efi partition"
	@echo "                 Same fallback logic as flash-bootimage for the firehose"
	@echo "  flash-yocto    Flash the complete unmodified Yocto release via QDL"
	@echo "                 Programs every rawprogram*/patch* in the Yocto deploy dir"
	@echo "  flash-lava     Package loader + kernel into a flat tarball and flash a"
	@echo "                 remote lab board via LAVA instead of local USB QDL."
	@echo "                 Output: monaco/output/monaco-flash.qcomflash.tar.gz"
	@echo "                 (combines what flash-bootimage + flash-uki flash; no rootfs)"
	@echo "  flash-lava-yocto  Package the COMPLETE Yocto release (incl."
	@echo "                 rootfs.img) for LAVA (monaco/output/monaco-yocto.qcomflash.tar.gz);"
	@echo "                 the LAVA counterpart of flash-yocto (needs 'make yocto')"
	@echo "  flash-lava-test  Flash a remote lab board via LAVA AND run the"
	@echo "                 test-definitions suite (boot-handoff, remoteproc-smoke,"
	@echo "                 fastrpc, optee-xtest) against it; see qcom/lava/README.md"
	@echo ""
	@echo "Firmware blob targets (alternative to 'make yocto')"
	@echo "  fetch-blobs    Download the eMMC firehose and partition layout, no Yocto build needed"
	@echo "                 Sources: softwarecenter.qualcomm.com + qcom-ptool"
	@echo "                 Output: monaco/blobs/  (flash targets use this as a fallback)"
	@echo "                 Lookup order: monaco/input/ -> Yocto deploy dir -> monaco/blobs/"
	@echo "  fetch-blobs-clean  Remove monaco/blobs/"
	@echo ""
	@echo "Yocto targets"
	@echo "  yocto          Clone meta-qcom-arduino (if absent) and build the ventuno-q BSP image via kas"
	@echo "                 Output: yocto/build/tmp/deploy/images/ventuno-q/"
	@echo "  yocto-clean    Remove the cloned meta-qcom-arduino directory"
	@echo ""
	@echo "Clean targets"
	@echo "  optee-os-clean, u-boot-clean, tfa-clean, linux-clean,"
	@echo "  buildroot-clean, uki-clean, bootimage-clean, yocto-clean,"
	@echo "  linux-firmware-clean, dsp-runtime-clean"
	@echo ""
	@echo "Configurable variables (override on the command line or in the environment)"
	@echo "  LINUX_DEFCONFIG       Kernel defconfig                    (default: defconfig)"
	@echo "  U-BOOT_CONFIG         U-Boot defconfig                    (default: qcom_defconfig)"
	@echo "  U_BOOT_DEVICE_TREE    U-Boot device tree                  (default: qcom/monaco-arduino-monza)"
	@echo "  TZ_IMAGE              TZ image: bl2 or u-boot-spl         (default: bl2; same value for build and flash)"
	@echo "  TF_A_FLAGS            Flags for TF-A make                 (default: PLAT=monza SPD=opteed)"
	@echo "  LINUX_CMDLINE         Kernel command line in UKI          (default: root=/dev/ram0 rw console=ttyMSM0 ...)"
	@echo "  EFI_BIN_SIZE          Size of the FAT32 image             (default: 512M)"
	@echo "  SECTOOL               sectools with QTI-REMOTE signing    (default: sectools from PATH)"
	@echo "  TZ_PROFILE            TZ security profile for sign-bl2    (default: \$$(QTI_SIGN_DIR)/monaco_security_profile.xml)"
	@echo "  CASS_CAPABILITY, QTI_SIGN_SERVER_URL, QTI_SIGN_SERVER_PORT  QTI remote signing"

################################################################################
# OP-TEE OS
################################################################################
.PHONY: optee-os optee-os-clean

optee-os: optee-os-common

optee-os-clean: optee-os-clean-common

################################################################################
# U-Boot
#
# Configures with $(U-BOOT_CONFIG), board/qualcomm/tfa-optee.config
# (CONFIG_TEE/CONFIG_OPTEE) and arduino-ventuno-q.config. BL31 hands over no
# device tree, so U-Boot runs with the one it carries ($(U_BOOT_DEVICE_TREE)).
################################################################################
U-BOOT_EXPORTS       = CROSS_COMPILE="$(CCACHE)$(AARCH64_CROSS_COMPILE)"
U-BOOT_CONFIG       ?= qcom_defconfig
U-BOOT_FRAGMENTS    ?= tfa-optee.config arduino-ventuno-q.config
U_BOOT_DEVICE_TREE  ?= qcom/monaco-arduino-monza

.PHONY: u-boot u-boot-clean

u-boot:
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT_PATH) $(U-BOOT_CONFIG) $(U-BOOT_FRAGMENTS)
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT_PATH) -j$(shell nproc) \
		DEVICE_TREE=$(U_BOOT_DEVICE_TREE)

u-boot-clean:
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT_PATH) clean

################################################################################
# U-Boot SPL (TZ_IMAGE=u-boot-spl)
#
# SPL is the TZ image in place of TF-A BL2: XBL starts it at EL3 at TZ_ENTRY
# in system IMEM. SPL loads BL31, OP-TEE and U-Boot from the FIT that XBL has
# loaded from the uefi partition (see tfa), then starts BL31.
# spl/u-boot-spl.elf is SPL with its device tree, wrapped as an ELF for XBL.
#
# SPL builds in its own U-Boot tree ($(U-BOOT-SPL_PATH)): U-Boot builds in
# its source tree, and a tree with a .config refuses a second build with O=.
#
# Generates:
#   monaco/output/u-boot-spl.elf  SPL, the TZ image before signing
################################################################################
U-BOOT-SPL_CONFIG ?= qcom_monaco_spl_defconfig
# TF-A BL2_BASE (plat/qti/hoya/monaco/monza/inc/platform_def.h); the SPL
# defconfig sets the same CONFIG_SPL_TEXT_BASE.
TZ_ENTRY           = 0x14680000
SPL_ELF            = $(CURDIR)/monaco/output/u-boot-spl.elf

.PHONY: u-boot-spl u-boot-spl-clean

u-boot-spl:
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT-SPL_PATH) $(U-BOOT-SPL_CONFIG)
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT-SPL_PATH) -j$(shell nproc) \
		spl/u-boot-spl.elf
	$(AARCH64_CROSS_COMPILE)readelf -h $(U-BOOT-SPL_PATH)/spl/u-boot-spl.elf | \
		grep -q 'Entry point address: *$(TZ_ENTRY)$$' || \
		{ echo "ERROR: u-boot-spl.elf does not start at $(TZ_ENTRY)"; exit 1; }
	@mkdir -p $(CURDIR)/monaco/output
	cp $(U-BOOT-SPL_PATH)/spl/u-boot-spl.elf $(SPL_ELF)

u-boot-spl-clean:
	$(U-BOOT_EXPORTS) $(MAKE) -C $(U-BOOT-SPL_PATH) clean

################################################################################
# ARM Trusted Firmware
#
# TZ_IMAGE selects the TZ image, the stage XBL starts from the tz partition:
#   bl2         TF-A BL2 (default). BL2 loads BL31, OP-TEE and U-Boot from the
#               FIP in the uefi partition.
#   u-boot-spl  U-Boot SPL. XBL loads the uefi partition, a FIT with the same
#               three images (monaco/uefi.its), to FIP_LOAD_ADDR; SPL loads
#               them from there and starts BL31 with the interface BL2 uses,
#               so TF-A builds only BL31.
# Pass the same TZ_IMAGE to the build and the flash targets.
#
# Build order:  optee-os -> u-boot [-> u-boot-spl] -> tfa
#               (BL32=tee-raw.bin, BL33=u-boot.bin)
#
# Generates:
#   monaco/output/tz.mbn    TZ_IMAGE=bl2: BL2 built by TF-A and signed into
#                          tz.mbn by sign-bl2 (QTI remote signing). Without
#                          CASS_CAPABILITY tfa leaves it out; the flash
#                          targets then take monaco/input/tz.mbn.
#   monaco/output/u-boot-spl.mbn
#                          TZ_IMAGE=u-boot-spl: U-Boot SPL signed by sign-spl,
#                          or else monaco/input/u-boot-spl.mbn.
#   monaco/output/uefi.elf  The FIP (bl2) or the FIT (u-boot-spl) with BL31 +
#                          OP-TEE OS + U-Boot, in an ELF at 0xaf000000 with a
#                          qtestsign MBN v6 test signature. Linked here rather
#                          than by TF-A's generate_fip_elf.sh, which clones
#                          qtestsign unpinned. uefi.elf.tz-image records the
#                          TZ_IMAGE it was built for.
################################################################################
TZ_IMAGE     ?= bl2
ifeq ($(filter bl2 u-boot-spl,$(TZ_IMAGE)),)
$(error TZ_IMAGE must be bl2 or u-boot-spl)
endif

TF_A_EXPORTS  = CROSS_COMPILE="$(AARCH64_CROSS_COMPILE)"
TF_A_FLAGS   ?= PLAT=monza SPD=opteed
FIP_LOAD_ADDR = 0xaf000000
# The uefi partition, in bytes.
UEFI_PART_SIZE = 5242880

BL32_BIN      = $(OPTEE_OS_PATH)/out/arm/core/tee-raw.bin
BL33_BIN      = $(U-BOOT_PATH)/u-boot.bin
BL2_ELF       = $(TF_A_PATH)/build/monza/release/bl2/bl2.elf
BL31_BIN      = $(TF_A_PATH)/build/monza/release/bl31.bin
FIP_BIN       = $(TF_A_PATH)/build/monza/release/fip.bin

# sectools with QTI remote signing (QTI-REMOTE) comes with the Qualcomm
# signing package; the public Software Center release lacks that mode.
SECTOOL      ?= sectools

# XBL authenticates the TZ image with the QTI authenticator even with secure
# boot disabled, so BL2 or SPL needs a QTI signature; a qtestsign signature is
# not accepted. The security profile, the capability and the signing server
# come with a Qualcomm signing account; none of them is needed to build.
# QTI_SIGN_FLAGS stays empty: Monaco signs with the default signature format
# (unlike the RSA-only QCS615). Pass extra sectools flags on the command line.
QTI_SIGN_DIR         ?=
TZ_PROFILE           ?= $(QTI_SIGN_DIR)/monaco_security_profile.xml
CASS_CAPABILITY      ?=
QTI_SIGN_SERVER_URL  ?=
QTI_SIGN_SERVER_PORT ?=
QTI_SIGN_FLAGS        =

.PHONY: tfa tfa-clean sign-bl2 sign-spl qtestsign-fetch

# XBL expects a SWIV segment in the Monaco TZ image, at a fixed pIMEM address.
# swiv_build_utility.py adds it; this copy has the "monaco" case, which the
# lemans/security one lacks.
SWIV_SCRIPT          ?= $(CURDIR)/monaco/security/swiv_build_utility.py

# sign-tz <TZ image ELF> <signed image>: add the SWIV segment to the TZ image,
# sign it into monaco/output/<signed image> through the QTI remote signing
# service (CASS), then validate it.
define sign-tz
	@[ -n "$(CASS_CAPABILITY)" ] || { echo "$@: set CASS_CAPABILITY"; exit 1; }
	@[ -n "$(QTI_SIGN_SERVER_URL)" ] || { echo "$@: set QTI_SIGN_SERVER_URL"; exit 1; }
	@[ -n "$(QTI_SIGN_SERVER_PORT)" ] || { echo "$@: set QTI_SIGN_SERVER_PORT"; exit 1; }
	@test -f "$(TZ_PROFILE)" || { echo "$@: $(TZ_PROFILE) not found: set QTI_SIGN_DIR or TZ_PROFILE"; exit 1; }
	@test -f $(1) || { echo "$@: $(1) not found: build it first"; exit 1; }
	@mkdir -p $(CURDIR)/monaco/output
	python3 $(SWIV_SCRIPT) $(CURDIR)/monaco/output/tz-swiv.elf $(1) monaco
	$(SECTOOL) secure-image $(CURDIR)/monaco/output/tz-swiv.elf \
		--outfile $(CURDIR)/monaco/output/$(2).tmp \
		--image-id TZ \
		--security-profile $(TZ_PROFILE) \
		--qti --sign --signing-mode QTI-REMOTE $(QTI_SIGN_FLAGS) \
		--cass-capability $(CASS_CAPABILITY) \
		--qti-remote-signing-server-url $(QTI_SIGN_SERVER_URL) \
		--qti-remote-signing-server-port $(QTI_SIGN_SERVER_PORT)
	$(SECTOOL) secure-image $(CURDIR)/monaco/output/$(2).tmp --validate --qti \
		--image-id TZ --security-profile $(TZ_PROFILE)
	mv $(CURDIR)/monaco/output/$(2).tmp $(CURDIR)/monaco/output/$(2)
	rm -f $(CURDIR)/monaco/output/tz-swiv.elf
	@echo "Signed $(notdir $(1)) -> monaco/output/$(2) (QTI remote signing)"
endef

# sign-bl2: sign the freshly built BL2 into tz.mbn.
sign-bl2:
	$(call sign-tz,$(BL2_ELF),tz.mbn)

# sign-spl: sign the freshly built U-Boot SPL into u-boot-spl.mbn.
sign-spl:
	$(call sign-tz,$(SPL_ELF),u-boot-spl.mbn)

# qtestsign: test-signs uefi.elf (MBN v6, image type aboot); no secrets.
QTESTSIGN_PATH ?= $(ROOT)/qtestsign
QTESTSIGN_REPO ?= https://github.com/msm8916-mainline/qtestsign
QTESTSIGN_REV  ?= 0eef3b552b1ada848f22bad38ab2e40407307c5b
FIP_WORK        = $(CURDIR)/monaco/output/.fip

qtestsign-fetch:
	[ -d $(QTESTSIGN_PATH) ] || git clone -q $(QTESTSIGN_REPO) $(QTESTSIGN_PATH)
	git -C $(QTESTSIGN_PATH) cat-file -e $(QTESTSIGN_REV) 2>/dev/null || \
		git -C $(QTESTSIGN_PATH) fetch -q $(QTESTSIGN_REPO)
	git -C $(QTESTSIGN_PATH) checkout -q $(QTESTSIGN_REV)

# sign-if-cass <sign target> <signed image>: run the sign target when
# CASS_CAPABILITY is set; a signed image from an earlier build no longer
# matches this one, so it is removed first.
define sign-if-cass
	@mkdir -p $(CURDIR)/monaco/output
	rm -f $(CURDIR)/monaco/output/$(2)
	@if [ -n "$(CASS_CAPABILITY)" ]; then \
		$(MAKE) --no-print-directory $(1); \
	else \
		echo "NOTE: CASS_CAPABILITY is not set, so $(TZ_IMAGE) is not signed: run 'make $(1)'"; \
		echo "      or place a QTI-signed $(2) in monaco/input/"; \
	fi
endef

# wrap-uefi <image>: wrap the FIP or the FIT in an ELF at FIP_LOAD_ADDR,
# test-sign it into monaco/output/uefi.elf and record TZ_IMAGE.
define wrap-uefi
	rm -rf $(FIP_WORK) && mkdir -p $(FIP_WORK)
	$(AARCH64_CROSS_COMPILE)objcopy -I binary -B aarch64 -O elf64-littleaarch64 \
		$(1) $(FIP_WORK)/fip.o
	$(AARCH64_CROSS_COMPILE)ld $(FIP_WORK)/fip.o -o $(FIP_WORK)/fip_unsigned.elf -EL \
		-T $(TF_A_PATH)/tools/qti/fip-elf.lds \
		--defsym=ELFENTRY=$(FIP_LOAD_ADDR) -Ttext=$(FIP_LOAD_ADDR)
	python3 $(QTESTSIGN_PATH)/qtestsign.py -v6 aboot \
		-o $(CURDIR)/monaco/output/uefi.elf $(FIP_WORK)/fip_unsigned.elf
	rm -rf $(FIP_WORK)
	@[ $$(stat -c %s $(CURDIR)/monaco/output/uefi.elf) -le $(UEFI_PART_SIZE) ] || \
		{ echo "ERROR: uefi.elf does not fit in the uefi partition"; exit 1; }
	echo $(TZ_IMAGE) > $(CURDIR)/monaco/output/uefi.elf.tz-image
endef

ifeq ($(TZ_IMAGE),bl2)
tfa: optee-os u-boot qtestsign-fetch
	$(TF_A_EXPORTS) $(MAKE) -C $(TF_A_PATH) -j$(shell nproc) $(TF_A_FLAGS) \
		BL32=$(BL32_BIN) \
		BL33=$(BL33_BIN) \
		fip all
	$(call sign-if-cass,sign-bl2,tz.mbn)
	$(call wrap-uefi,$(FIP_BIN))
else
# The FIT stores its images after the FIT structure (mkimage -E), so SPL only
# copies the structure into its early malloc pool. SPL copies U-Boot to
# 0xaf400000 while it still reads the FIT at FIP_LOAD_ADDR, so the FIT must
# stay below that address (FIT_MAX_SIZE), and SPL must read it there.
UEFI_ITS     = $(CURDIR)/monaco/uefi.its
UEFI_WORK    = $(CURDIR)/monaco/output/.uefi
FIT_MAX_SIZE = 0x400000
MKIMAGE      = $(U-BOOT_PATH)/tools/mkimage

tfa: optee-os u-boot u-boot-spl qtestsign-fetch
	$(TF_A_EXPORTS) $(MAKE) -C $(TF_A_PATH) -j$(shell nproc) $(TF_A_FLAGS) bl31
	$(call sign-if-cass,sign-spl,u-boot-spl.mbn)
	grep -qx 'CONFIG_SPL_LOAD_FIT_ADDRESS=$(FIP_LOAD_ADDR)' $(U-BOOT-SPL_PATH)/.config || \
		{ echo "ERROR: SPL does not read the FIT at $(FIP_LOAD_ADDR)"; exit 1; }
	rm -rf $(UEFI_WORK) && mkdir -p $(UEFI_WORK)
	cp $(UEFI_ITS) $(BL31_BIN) $(BL32_BIN) $(BL33_BIN) $(UEFI_WORK)/
	cd $(UEFI_WORK) && $(MKIMAGE) -E -B 0x1000 -f uefi.its uefi.itb
	$(MKIMAGE) -l $(UEFI_WORK)/uefi.itb
	@[ $$(stat -c %s $(UEFI_WORK)/uefi.itb) -le $$(($(FIT_MAX_SIZE))) ] || \
		{ echo "ERROR: uefi.itb is larger than $(FIT_MAX_SIZE) bytes"; exit 1; }
	$(call wrap-uefi,$(UEFI_WORK)/uefi.itb)
	rm -rf $(UEFI_WORK)
endif

tfa-clean:
	$(TF_A_EXPORTS) $(MAKE) -C $(TF_A_PATH) $(TF_A_FLAGS) clean

################################################################################
# Linux kernel
#
# linux-defconfig applies $(LINUX_DEFCONFIG) and the options below; linux runs
# it when there is no .config. All drivers on the boot / OP-TEE / DSP path
# must be built in: the rootfs is a RAM initramfs embedded in the UKI with no
# module autoloading, so linux-defconfig disables CONFIG_MODULES and linux
# fails if one of LINUX_ON_CONFIGS is not built in.
#
# LINUX_ON_CONFIGS: PAS remoteprocs with the OP-TEE backend, GLINK over SMEM
# with the IPCC mailbox, QRTR and FastRPC for the ADSP, CDSP and GPDSP0, the
# DMA-BUF heaps FastRPC clients allocate from, MEMTEST (memtest=<N> on the
# command line), and the Adreno 623 with its GMU (DRM_MSM, SA_GPUCC_8775P,
# which also drives the QCS8300 GPU clock controller).
# LINUX_OFF_CONFIGS: linux fails if one of them is set.
#   ARM_SMCCC_SOC_ID: the SMCCC SoC ID device registers before the Qualcomm
#   socinfo device and takes soc0, whose soc_id then reads jep106:0070:<id>;
#   the Qualcomm AI Runtime reads soc0's soc_id as a number and aborts.
#
# Linux runs at EL2 with no hypervisor underneath: the monaco-el2 overlay
# hands it the resources a hypervisor would own. The kernel has no composite
# monaco-arduino-monza-el2.dtb, so linux builds the base DTB with symbols (-@)
# and the overlay, and fdtoverlay merges them.
#
# Generates:
#   linux/arch/arm64/boot/vmlinuz.efi
#   linux/arch/arm64/boot/dts/qcom/monaco-arduino-monza-el2.dtb
################################################################################
LINUX_EXPORTS     = ARCH=arm64 CROSS_COMPILE="$(CCACHE)$(AARCH64_CROSS_COMPILE)"
LINUX_DEFCONFIG  ?= defconfig
LINUX_ON_CONFIGS  = \
	REMOTEPROC QCOM_Q6V5_PAS QCOM_SYSMON QCOM_PAS QCOM_PAS_TEE QCOM_SCM \
	RPMSG RPMSG_QCOM_GLINK RPMSG_QCOM_GLINK_SMEM QCOM_SMEM QCOM_SMP2P \
	QCOM_SMSM QCOM_IPCC QCOM_AOSS_QMP QCOM_RPMHPD QCOM_COMMAND_DB \
	QRTR QRTR_SMD QCOM_PD_MAPPER \
	QCOM_FASTRPC CMA DMA_CMA DMABUF_HEAPS DMABUF_HEAPS_SYSTEM DMABUF_HEAPS_CMA \
	QCOM_SOCINFO MEMTEST DRM_MSM SA_GPUCC_8775P
LINUX_OFF_CONFIGS = ARM_SMCCC_SOC_ID
# The FastRPC runtime is picked by the DT model (see dsp-runtime).
LINUX_DT_MODEL    = Arduino VENTUNO Q
LINUX_DT          = monaco-arduino-monza
LINUX_DT_OVERLAY  = monaco-el2
LINUX_DTS_DIR     = $(LINUX_PATH)/arch/arm64/boot/dts/qcom

.PHONY: linux-defconfig linux linux-clean

linux-defconfig:
	$(LINUX_EXPORTS) $(MAKE) -C $(LINUX_PATH) mrproper
	$(LINUX_EXPORTS) $(MAKE) -C $(LINUX_PATH) $(LINUX_DEFCONFIG)
	$(LINUX_EXPORTS) $(LINUX_PATH)/scripts/config --file $(LINUX_PATH)/.config \
		-e TEE \
		-e OPTEE \
		-d QCOMTEE \
		-e DEVTMPFS \
		-e EFI \
		-e EFI_STUB \
		-e EFI_ZBOOT \
		-e VIRTUALIZATION \
		-e KVM \
		-d LOCALVERSION_AUTO \
		-d MODULES \
		$(addprefix -d ,$(LINUX_OFF_CONFIGS)) $(addprefix -e ,$(LINUX_ON_CONFIGS))
	$(LINUX_EXPORTS) $(MAKE) -C $(LINUX_PATH) olddefconfig

linux:
	@if [ ! -f $(LINUX_PATH)/.config ]; then $(MAKE) linux-defconfig; fi
	@for c in $(LINUX_ON_CONFIGS); do \
		grep -qx "CONFIG_$$c=y" $(LINUX_PATH)/.config || \
		{ echo "ERROR: CONFIG_$$c is not built in: run 'make linux-defconfig'"; exit 1; }; \
	done
	@for c in $(LINUX_OFF_CONFIGS); do \
		! grep -q "^CONFIG_$$c=" $(LINUX_PATH)/.config || \
		{ echo "ERROR: CONFIG_$$c is set: run 'make linux-defconfig'"; exit 1; }; \
	done
	$(LINUX_EXPORTS) $(MAKE) -C $(LINUX_PATH) -j$(shell nproc) \
		DTC_FLAGS_$(LINUX_DT)=-@ \
		Image vmlinuz.efi qcom/$(LINUX_DT).dtb qcom/$(LINUX_DT_OVERLAY).dtbo
	$(LINUX_PATH)/scripts/dtc/fdtoverlay -i $(LINUX_DTS_DIR)/$(LINUX_DT).dtb \
		-o $(LINUX_DTB) $(LINUX_DTS_DIR)/$(LINUX_DT_OVERLAY).dtbo
	$(LINUX_PATH)/scripts/dtc/dtc -q -I dtb -O dts $(LINUX_DTB) | \
		grep -qF 'model = "$(LINUX_DT_MODEL)";'

# fdtoverlay writes LINUX_DTB, which the kernel's clean does not know about.
linux-clean:
	$(LINUX_EXPORTS) $(MAKE) -C $(LINUX_PATH) clean
	rm -f $(LINUX_DTB)

################################################################################
# UKI: Unified Kernel Image (efi.bin)
#
# Bundles the kernel, DTB, initramfs, and command line into a single EFI
# binary using ukify, then builds a fresh FAT32 image holding it both as
#   EFI/Linux/uki.efi       Unified Kernel Image
#   EFI/BOOT/bootaa64.efi   the removable-media fallback boot entry, which
#                           U-Boot's bootefi bootmgr starts
# with 512-byte sectors, the eMMC block size. 512 MiB is the size of the efi
# partition.
#
# Host dependencies:
#   apt install systemd-ukify mtools dosfstools
#
# Generates:
#   monaco/output/efi.bin   FAT32 image (512 MiB)
################################################################################
LINUX_IMAGE   = $(LINUX_PATH)/arch/arm64/boot/vmlinuz.efi
LINUX_DTB     = $(LINUX_DTS_DIR)/$(LINUX_DT)-el2.dtb
BR_INITRAMFS  = $(ROOT)/out-br/images/rootfs.cpio.gz
UKI_STUB      = $(CURDIR)/monaco/ukify/linuxaa64.efi.stub
EFI_BIN_SIZE  = 512M

LINUX_CMDLINE ?= \
	root=/dev/ram0 rw \
	console=ttyMSM0,115200 \
	earlycon \
	qcom_scm.download_mode=1

.PHONY: uki uki-clean

uki: linux buildroot
	@mkdir -p $(CURDIR)/monaco/output
	rm -f $(LINUX_PATH)/uki.efi $(CURDIR)/monaco/output/efi.bin
	ukify build \
		--linux=$(LINUX_IMAGE) \
		--initrd=$(BR_INITRAMFS) \
		--cmdline='$(strip $(LINUX_CMDLINE))' \
		--efi-arch=aa64 \
		--stub=$(UKI_STUB) \
		--os-release=@/etc/os-release \
		--devicetree=$(LINUX_DTB) \
		--output=$(LINUX_PATH)/uki.efi
	truncate -s $(EFI_BIN_SIZE) $(CURDIR)/monaco/output/efi.bin
	mkfs.fat -F 32 -S 512 $(CURDIR)/monaco/output/efi.bin
	mmd -i $(CURDIR)/monaco/output/efi.bin ::/EFI
	mmd -i $(CURDIR)/monaco/output/efi.bin ::/EFI/BOOT
	mmd -i $(CURDIR)/monaco/output/efi.bin ::/EFI/Linux
	mcopy -i $(CURDIR)/monaco/output/efi.bin $(LINUX_PATH)/uki.efi ::/EFI/Linux/uki.efi
	mcopy -i $(CURDIR)/monaco/output/efi.bin $(LINUX_PATH)/uki.efi ::/EFI/BOOT/bootaa64.efi

uki-clean:
	rm -f $(LINUX_PATH)/uki.efi $(CURDIR)/monaco/output/efi.bin

################################################################################
# Loader image (tz.mbn + uefi.elf)
#
# Builds uefi.elf via optee-os -> u-boot -> tfa. The tfa target builds the
# BL2 (or, with TZ_IMAGE=u-boot-spl, U-Boot SPL and BL31) and, with
# CASS_CAPABILITY set, signs the TZ image into tz.mbn (or u-boot-spl.mbn).
################################################################################
.PHONY: bootimage bootimage-clean

bootimage: optee-os u-boot tfa

bootimage-clean: tfa-clean optee-os-clean u-boot-clean
	rm -f monaco/output/tz.mbn monaco/output/u-boot-spl.mbn monaco/output/uefi.elf \
	      monaco/output/uefi.elf.tz-image

################################################################################
# Flash helpers
#
# The VENTUNO Q boots from eMMC: one user area with 512-byte sectors, not UFS
# LUNs. qdl writes each image to its partition by name ('write <partition>
# <file>'), so no rawprogram or patch file is needed and the partition table,
# XBL and the rest of the stock boot firmware stay as they are. Both targets
# resolve the firehose programmer monaco/input/ -> Yocto deploy ->
# monaco/blobs/ ('make fetch-blobs'), copy it next to the build outputs in
# monaco/output/ and run qdl there with the board in EDL:
#
#   flash-bootimage   Writes the signed TZ image to tz_a and tz_b and
#                  uefi.elf to uefi_a and uefi_b, so the boot chain cannot
#                  fall back to the stock images. Requires
#                  monaco/output/uefi.elf ('make bootimage', with the same
#                  TZ_IMAGE) and a tz.mbn (or u-boot-spl.mbn), from
#                  monaco/output/ (sign-bl2, sign-spl) or else monaco/input/.
#
#   flash-uki      Writes efi.bin to the efi partition. Requires
#                  monaco/output/efi.bin; run 'make uki' first. Kernel-only
#                  update, without reflashing the loader.
#
#   flash-lava     Packages the same images into a single flat tarball
#                  (monaco/output/monaco-flash.qcomflash.tar.gz) and flashes
#                  a REMOTE lab board via LAVA. See monaco/lava/.
#   flash-lava-yocto  The LAVA counterpart of flash-yocto: packages the
#                  complete Yocto release (incl. rootfs.img) as a flat tarball
#                  (monaco/output/monaco-yocto.qcomflash.tar.gz) and flashes
#                  it to a remote lab board.
################################################################################
FIREHOSE    = prog_firehose_ddr.elf
QDL_STORAGE = emmc
# The signed TZ image: tz.mbn (BL2) or u-boot-spl.mbn (SPL), from
# monaco/output/ (sign-bl2, sign-spl) or else monaco/input/.
TZ_MBN_NAME = $(if $(filter bl2,$(TZ_IMAGE)),tz.mbn,u-boot-spl.mbn)
TZ_SIGN     = $(if $(filter bl2,$(TZ_IMAGE)),sign-bl2,sign-spl)
TZ_MBN      = $(firstword $(wildcard $(CURDIR)/monaco/output/$(TZ_MBN_NAME) $(CURDIR)/monaco/input/$(TZ_MBN_NAME)))

FLASH_BOOTIMAGE_FILES = $(FIREHOSE)
FLASH_UKI_FILES       = $(FIREHOSE)

# resolve-files <files> <destination>: copy each file from monaco/input/, the
# Yocto flash directory or monaco/blobs/, in that order.
define resolve-files
	@for f in $(1); do \
		if [ -f "$(CURDIR)/monaco/input/$$f" ]; then \
			cp "$(CURDIR)/monaco/input/$$f" "$(2)/$$f"; \
		elif [ -f "$(YOCTO_FLASH)/$$f" ]; then \
			echo "Copying $$f from Yocto flash directory..."; \
			cp "$(YOCTO_FLASH)/$$f" "$(2)/$$f"; \
		elif [ -f "$(BLOBS_DIR)/$$f" ]; then \
			echo "Copying $$f from blobs directory..."; \
			cp "$(BLOBS_DIR)/$$f" "$(2)/$$f"; \
		else \
			echo "ERROR: $$f not found in monaco/input/, $(YOCTO_FLASH), or $(BLOBS_DIR)"; \
			echo "       Run 'make fetch-blobs' or 'make yocto', or copy it manually to monaco/input/"; \
			exit 1; \
		fi; \
	done
endef

define check-bootimage
	@if [ ! -f "$(CURDIR)/monaco/output/uefi.elf" ]; then \
		echo "ERROR: monaco/output/uefi.elf not found"; \
		echo "       Run 'make bootimage' first to build the boot chain."; \
		exit 1; \
	fi
	@[ "$$(cat $(CURDIR)/monaco/output/uefi.elf.tz-image 2>/dev/null)" = $(TZ_IMAGE) ] || { \
		echo "ERROR: monaco/output/uefi.elf was not built for TZ_IMAGE=$(TZ_IMAGE)"; \
		echo "       Run 'make bootimage TZ_IMAGE=$(TZ_IMAGE)' first."; \
		exit 1; }
	@if [ -z "$(TZ_MBN)" ]; then \
		echo "ERROR: no $(TZ_MBN_NAME) in monaco/output/ or monaco/input/"; \
		echo "       Run 'make $(TZ_SIGN)' or place a QTI-signed $(TZ_MBN_NAME) in monaco/input/."; \
		exit 1; \
	fi
endef

define check-uki
	@if [ ! -f "$(CURDIR)/monaco/output/efi.bin" ]; then \
		echo "ERROR: monaco/output/efi.bin not found"; \
		echo "       Run 'make uki' first to build the UKI image."; \
		exit 1; \
	fi
endef

.PHONY: flash-bootimage flash-uki

flash-bootimage:
	$(check-bootimage)
	$(call resolve-files,$(FLASH_BOOTIMAGE_FILES),$(CURDIR)/monaco/output)
	cd $(CURDIR)/monaco/output && \
		qdl --debug --storage $(QDL_STORAGE) $(FIREHOSE) \
			write tz_a $(TZ_MBN) write tz_b $(TZ_MBN) \
			write uefi_a uefi.elf write uefi_b uefi.elf

flash-uki:
	$(check-uki)
	$(call resolve-files,$(FLASH_UKI_FILES),$(CURDIR)/monaco/output)
	cd $(CURDIR)/monaco/output && \
		qdl --debug --storage $(QDL_STORAGE) $(FIREHOSE) write efi efi.bin

################################################################################
# fetch-blobs: Download the eMMC firehose and partition layout (no Yocto build)
#
# Fetches what the flash targets and flash-lava need besides the build
# outputs, without running the full OE build. All artifacts are publicly
# accessible; no Qualcomm account required.
#
# Sources:
#   softwarecenter.qualcomm.com  QCS8300 boot binaries zip, the one meta-qcom
#     deploys for the ventuno-q machine; only its firehose programmer
#     (prog_firehose_ddr.elf) is kept
#   github.com/qualcomm-linux/qcom-ptool  the eMMC partition layout
#     (rawprogram0.xml, generated from platforms/boards/qcs8275-monza.yaml),
#     from which flash-lava takes the tz, uefi and efi sectors
#
# Output: monaco/blobs/, a flat directory with the same file names as
# YOCTO_FLASH. The flash targets check this directory as a fallback when a
# file is absent from monaco/input/ and the Yocto deploy directory.
################################################################################
BLOBS_VERSION  = 00154
BLOBS_DIR      = $(CURDIR)/monaco/blobs
BLOBS_STAMP    = $(BLOBS_DIR)/.fetch-complete-$(BLOBS_VERSION)

BOOTBIN_BASE   = https://softwarecenter.qualcomm.com/nexus/generic/product/chip/tech-package/QCS8300_bootbinaries.1.0/qcs8300_bootbinaries.1.0-test-device-public/$(BLOBS_VERSION)
BOOTBIN_ZIP    = QCS8300_bootbinaries_$(BLOBS_VERSION).zip
BOOTBIN_URL    = $(BOOTBIN_BASE)/$(BOOTBIN_ZIP)
BOOTBIN_SHA256 = 60c2bf5cd825c3bfa3c6275e8819805c00ea206656fac1c3bd78289f337e0380

PTOOL_REPO     = https://github.com/qualcomm-linux/qcom-ptool.git
# Pinned: qcom-ptool has no release tags and its platform-source format
# drifts on the default branch. Bump this deliberately (and re-test).
PTOOL_REVISION = 5da6896fdfa1a7cb142e53145c543021d69fd9c9
PTOOL_DIR      = $(BLOBS_DIR)/qcom-ptool
PTOOL_BOARD    = qcs8275-monza

.PHONY: fetch-blobs fetch-blobs-clean

fetch-blobs: $(BLOBS_STAMP) dsp-runtime

$(BLOBS_STAMP):
	@mkdir -p $(BLOBS_DIR)
	@if ! echo "$(BOOTBIN_SHA256)  $(BLOBS_DIR)/$(BOOTBIN_ZIP)" | sha256sum --quiet -c 2>/dev/null; then \
		echo "Downloading QCS8300 boot binaries..."; \
		curl --retry 5 -s -S -L $(BOOTBIN_URL) -o $(BLOBS_DIR)/$(BOOTBIN_ZIP) || \
			{ rm -f $(BLOBS_DIR)/$(BOOTBIN_ZIP); exit 1; }; \
	fi
	@echo "$(BOOTBIN_SHA256)  $(BLOBS_DIR)/$(BOOTBIN_ZIP)" | sha256sum -c
	@unzip -q -o -j $(BLOBS_DIR)/$(BOOTBIN_ZIP) \
		QCS8300_bootbinaries/$(FIREHOSE) -d $(BLOBS_DIR)
	@# Partition layout: rawprogram0.xml of the eMMC user area via qcom-ptool.
	@if [ ! -d $(PTOOL_DIR) ]; then \
		echo "Fetching qcom-ptool @ $(PTOOL_REVISION)..."; \
		git init -q $(PTOOL_DIR); \
		git -C $(PTOOL_DIR) remote add origin $(PTOOL_REPO); \
		git -C $(PTOOL_DIR) fetch -q --depth=1 origin $(PTOOL_REVISION); \
		git -C $(PTOOL_DIR) checkout -q --detach FETCH_HEAD; \
	fi
	@if [ ! -x $(PTOOL_DIR)/.venv/bin/qcom-ptool ]; then \
		echo "Installing qcom-ptool into venv..."; \
		python3 -m venv $(PTOOL_DIR)/.venv; \
		$(PTOOL_DIR)/.venv/bin/pip install -q --no-cache-dir $(PTOOL_DIR); \
	fi
	@PTOOL=$(PTOOL_DIR)/.venv/bin/qcom-ptool; \
	cd $(PTOOL_DIR) && \
	$$PTOOL gen_partition --board platforms/boards/$(PTOOL_BOARD).yaml \
		-C platforms/$(PTOOL_BOARD) && \
	(cd platforms/$(PTOOL_BOARD)/emmc && $$PTOOL ptool -x partitions.xml) && \
	cp -f platforms/$(PTOOL_BOARD)/emmc/rawprogram0.xml $(BLOBS_DIR)/
	@touch $(BLOBS_STAMP)
	@echo "Blobs ready in $(BLOBS_DIR)/"

fetch-blobs-clean:
	rm -rf $(BLOBS_DIR)

################################################################################
# DSP and GPU firmware and the FastRPC runtime, staged into the buildroot
# overlay (monaco/overlay/):
#
#   linux-firmware  /lib/firmware/qcom/qcs8300/  the ADSP, CDSP and GPDSP0
#                   images the remoteproc firmware-name properties of the
#                   board DT name, their protection-domain lists, the QUP
#                   serial engine firmware (qupv3fw.elf, which Linux loads for
#                   the engines nothing earlier in the boot has set up) and
#                   the AudioReach topology the sound card requests, from
#                   linux-firmware; /lib/firmware/qcom/ the Adreno 623 GMU
#                   firmware and SQE microcode; /lib/firmware/ the licence
#                   and notice files they are distributed under. The EL2 DT
#                   turns the zap shader off, so its firmware is not
#                   installed.
#   dsp-runtime     /usr/share/qcom/  the FastRPC DSP runtime (fastrpc_shell_N,
#                   skels) from linux-msm/dsp-binaries and the conf.d yaml that
#                   maps the DT model to it.
#
# A DSP only loads a fastrpc_shell or skel whose segment hashes its signed
# image carries, so the runtime is the dsp-binaries runtime of the DSP build
# in FW_SRCREV (DSP_BUILD). The dsp-binaries Arduino Monza entry links the
# SA8775P-RIDE runtime, which those images reject, so the QCS8300-RIDE
# runtime of the same build is installed and linked under the Arduino Monza
# path instead. The topology is newer than FW_SRCREV, so it comes from its
# own pinned revision (FW_TPLG_REV). verify-blobs checks the pairs
# (qcom/scripts/dsp-runtime-check.py) and every staged file against
# monaco/dsp-firmware.sha256.
################################################################################
OVERLAY_DIR    = $(CURDIR)/monaco/overlay
# GitLab serves partial clones; git.kernel.org sends the whole tree.
FW_REPO       ?= https://gitlab.com/kernel-firmware/linux-firmware.git
FW_SRCREV     ?= 664f8b6adeba20be0960d9cb1b2ad8c5a4d7e0e3
FW_SOC         = qcom/qcs8300
FW_SOC_FILES   = adsp.mbn adspr.jsn adspua.jsn cdsp0.mbn cdspr.jsn gpdsp0.mbn qupv3fw.elf
FW_GPU_FILES   = qcom/a623_gmu.bin qcom/a650_sqe.fw
FW_LICENSES    = LICENSE.qcom LICENSE.qcom-2 qcom/NOTICE.txt
FW_TPLG_REV   ?= e8a8bc636565a2874b2123684b8ef23f30687c27
FW_TPLG        = qcom/qcs8300/arduino-monza-tplg.bin
FW_CLONE_DIR   = $(BLOBS_DIR)/linux-firmware
DSP_REPO      ?= https://github.com/linux-msm/dsp-binaries.git
DSP_TAG       ?= 20260916
DSP_CLONE_DIR  = $(BLOBS_DIR)/dsp-binaries
DSP_BUILD      = DSP.AT.1.0.1-00170-LEMANS-1
DSP_SRC_BOARD  = qcs8300/Qualcomm/QCS8300-RIDE
DSP_BOARD      = qcs8300/Arduino/Monza
DSP_DSPS       = adsp cdsp gdsp0
DSP_CONF       = hexagon-dsp-binaries-arduino-monza.yaml
DSP_PAIRS      = adsp.mbn:adsp cdsp0.mbn:cdsp gpdsp0.mbn:gdsp0
DSP_SHARE_DIR  = $(OVERLAY_DIR)/usr/share/qcom
FW_SHA256      = $(CURDIR)/monaco/dsp-firmware.sha256

.PHONY: linux-firmware linux-firmware-clean dsp-runtime dsp-runtime-clean verify-blobs

# Ensure the overlay directory exists so the buildroot rootfs assembly never
# fails on a missing BR2_ROOTFS_OVERLAY entry.
$(OVERLAY_DIR):
	@mkdir -p $(OVERLAY_DIR)

buildroot: verify-blobs | $(OVERLAY_DIR)

linux-firmware: | $(OVERLAY_DIR)
	@mkdir -p $(BLOBS_DIR)
	git -C $(FW_CLONE_DIR) cat-file -e $(FW_SRCREV) 2>/dev/null || { \
		rm -rf $(FW_CLONE_DIR) && \
		git init -q $(FW_CLONE_DIR) && \
		git -C $(FW_CLONE_DIR) fetch -q --depth=1 --filter=blob:none $(FW_REPO) $(FW_SRCREV); }
	git -C $(FW_CLONE_DIR) cat-file -e $(FW_TPLG_REV) 2>/dev/null || \
		git -C $(FW_CLONE_DIR) fetch -q --depth=1 --filter=blob:none $(FW_REPO) $(FW_TPLG_REV)
	@# Set on every run, so a clone made for an earlier file list gets the new files.
	git -C $(FW_CLONE_DIR) sparse-checkout set --no-cone $(addprefix /,$(FW_LICENSES)) \
		$(addprefix /$(FW_SOC)/,$(FW_SOC_FILES)) $(addprefix /,$(FW_GPU_FILES))
	git -C $(FW_CLONE_DIR) checkout -q $(FW_SRCREV)
	rm -rf $(OVERLAY_DIR)/lib
	mkdir -p $(OVERLAY_DIR)/lib/firmware/$(FW_SOC)
	for f in $(FW_LICENSES) $(FW_GPU_FILES); do \
		mkdir -p $(OVERLAY_DIR)/lib/firmware/$$(dirname $$f) && \
		cp $(FW_CLONE_DIR)/$$f $(OVERLAY_DIR)/lib/firmware/$$f || exit 1; \
	done
	cd $(FW_CLONE_DIR)/$(FW_SOC) && cp $(FW_SOC_FILES) $(OVERLAY_DIR)/lib/firmware/$(FW_SOC)/
	git -C $(FW_CLONE_DIR) show $(FW_TPLG_REV):$(FW_TPLG) > $(OVERLAY_DIR)/lib/firmware/$(FW_TPLG)
	git -C $(FW_CLONE_DIR) show $(FW_TPLG_REV):LICENSES/LICENCE.linaro > \
		$(OVERLAY_DIR)/lib/firmware/LICENCE.linaro
	@echo "linux-firmware staged in $(OVERLAY_DIR)/lib/firmware/ (pinned $(FW_SRCREV))"

linux-firmware-clean:
	rm -rf $(FW_CLONE_DIR) $(OVERLAY_DIR)/lib

dsp-runtime: | $(OVERLAY_DIR)
	@mkdir -p $(BLOBS_DIR)
	[ "$$(git -C $(DSP_CLONE_DIR) describe --tags --exact-match 2>/dev/null)" = $(DSP_TAG) ] || { \
		rm -rf $(DSP_CLONE_DIR) && \
		git clone -q --depth=1 --filter=blob:none --no-checkout --branch $(DSP_TAG) \
			$(DSP_REPO) $(DSP_CLONE_DIR) && \
		git -C $(DSP_CLONE_DIR) sparse-checkout set conf.d scripts \
			$(foreach d,$(DSP_DSPS),$(DSP_SRC_BOARD)/$(d)-$(DSP_BUILD)) && \
		git -C $(DSP_CLONE_DIR) checkout -q; }
	rm -rf $(OVERLAY_DIR)/usr
	mkdir -p $(DSP_SHARE_DIR)/conf.d
	for d in $(DSP_DSPS); do \
		printf 'Install: %s\t%s\t%s\n' $(DSP_SRC_BOARD) $$d $$d-$(DSP_BUILD); \
		printf 'Link: %s\t%s\n' $(DSP_SRC_BOARD)/dsp/$$d $(DSP_BOARD)/dsp/$$d; \
	done > $(BLOBS_DIR)/dsp-config.txt
	cd $(DSP_CLONE_DIR) && ./scripts/install.sh $(BLOBS_DIR)/dsp-config.txt $(DSP_SHARE_DIR)
	install -m 0644 $(DSP_CLONE_DIR)/conf.d/$(DSP_CONF) $(DSP_SHARE_DIR)/conf.d/
	grep -qxF '  $(LINUX_DT_MODEL):' $(DSP_SHARE_DIR)/conf.d/$(DSP_CONF)
	grep -qx '    DSP_LIBRARY_PATH: $(DSP_BOARD)/dsp' $(DSP_SHARE_DIR)/conf.d/$(DSP_CONF)
	@echo "DSP runtime staged in $(DSP_SHARE_DIR)/ (board: $(DSP_BOARD))"

dsp-runtime-clean:
	rm -rf $(DSP_CLONE_DIR) $(OVERLAY_DIR)/usr

verify-blobs: linux-firmware dsp-runtime
	python3 $(CURDIR)/qcom/scripts/dsp-runtime-check.py $(DSP_CLONE_DIR) \
		$(foreach p,$(DSP_PAIRS),$(OVERLAY_DIR)/lib/firmware/$(FW_SOC)/$(word 1,$(subst :, ,$(p))):$(DSP_SHARE_DIR)/$(DSP_BOARD)/dsp/$(word 2,$(subst :, ,$(p))))
	cd $(OVERLAY_DIR) && sha256sum --quiet -c $(FW_SHA256)
	@[ $$(cd $(OVERLAY_DIR) && find lib usr -type f | wc -l) -eq $$(wc -l < $(FW_SHA256)) ] || \
		{ echo "ERROR: $(OVERLAY_DIR) and $(FW_SHA256) list different files"; exit 1; }

################################################################################
# Yocto / kas: OE BSP image for the ventuno-q machine
#
# Clones meta-qcom-arduino (the Arduino board layer on top of meta-qcom) at a
# pinned revision and builds the ventuno-q BSP image via kas.
#
# Generates:
#   yocto/build/tmp/deploy/images/ventuno-q/
#
# The deploy directory contains all files needed by the flash targets, which
# take them from there when monaco/input/ lacks them.
################################################################################
META_QCOM_ARDUINO_REPO ?= https://github.com/qualcomm-linux/meta-qcom-arduino
META_QCOM_ARDUINO_REV  ?= bd88a3c1575ebfbeecae53bbe52b71bfeb5c652f
META_QCOM_ARDUINO_DIR  ?= $(CURDIR)/yocto/meta-qcom-arduino
YOCTO_MACHINE           = ventuno-q
YOCTO_DEPLOY            = $(CURDIR)/yocto/build/tmp/deploy/images/$(YOCTO_MACHINE)
YOCTO_FLASH             = $(YOCTO_DEPLOY)/core-image-base-$(YOCTO_MACHINE).rootfs.qcomflash

.PHONY: yocto flash-yocto yocto-clean

yocto:
	@echo "WARNING: this build fetches and compiles a full Yocto stack."
	@echo "         It can take several hours depending on your machine and network."
	@echo "         For build issues consult: https://github.com/qualcomm-linux/meta-qcom/blob/main/README.md"
	@echo ""
	@if [ ! -d $(META_QCOM_ARDUINO_DIR) ]; then \
		mkdir -p yocto; \
		git clone $(META_QCOM_ARDUINO_REPO) $(META_QCOM_ARDUINO_DIR); \
	fi
	git -C $(META_QCOM_ARDUINO_DIR) checkout -q $(META_QCOM_ARDUINO_REV)
	KAS_WORK_DIR=$(CURDIR)/yocto KAS_BUILD_DIR=$(CURDIR)/yocto/build \
		kas build $(META_QCOM_ARDUINO_DIR)/ci/$(YOCTO_MACHINE).yml
	mkdir -p $(CURDIR)/yocto/images
	ln -sfn $(YOCTO_FLASH) $(CURDIR)/yocto/images/$(YOCTO_MACHINE).qcomflash
	@echo ""
	@echo "Yocto build complete. Flash artifacts are at:"
	@echo "  $(YOCTO_DEPLOY)"

# flash-yocto: Flash the complete, unmodified Yocto release image.
#
# Programs the pristine $(YOCTO_FLASH) qcomflash directory as-is (boot
# firmware, CDT, partition table, efi.bin and rootfs.img) to check the board
# against the released BSP. No local build artifacts are substituted.
#
# NOTE: this overwrites whatever 'make flash-bootimage' / 'make flash-uki'
# installed. Re-run those afterward to restore your custom build.
flash-yocto:
	@if [ ! -f "$(YOCTO_FLASH)/$(FIREHOSE)" ]; then \
		echo "ERROR: Yocto flash image not found at $(YOCTO_FLASH)"; \
		echo "       Run 'make yocto' first to build the release image."; \
		exit 1; \
	fi
	cd $(YOCTO_FLASH) && \
		qdl --debug --storage $(QDL_STORAGE) $(FIREHOSE) rawprogram*.xml patch*.xml

yocto-clean:
	rm -rf $(META_QCOM_ARDUINO_DIR)

################################################################################
# flash-lava: Flash the loader + kernel to a lab board via LAVA (not USB).
#
# The LAVA lab boards are remote, so LAVA fetches a single flat tarball over
# HTTP onto its worker and runs qdl there (deploy: to: qdl + boot: method:
# qdl, storage: emmc). This target assembles exactly that tarball, so one
# LAVA job flashes what 'flash-bootimage' and 'flash-uki' would flash
# together: tz.mbn to tz_a/tz_b, uefi.elf to uefi_a/uefi_b and efi.bin to
# efi.
#
# LAVA passes qdl rawprogram files, not partition names, so the tarball
# carries a rawprogram0.xml for those partitions only, made by
# monaco/lava/rawprogram.py from the eMMC layout that fetch-blobs generates,
# and an empty patch0.xml: the partition table and the rest of the eMMC stay
# as they are.
#
# The combined qdl invocation the LAVA qdl boot method runs (storage: emmc):
#   qdl prog_firehose_ddr.elf rawprogram0.xml patch0.xml
#
# The tarball is flat (files at the root), so the LAVA job leaves 'path' unset.
# Output: monaco/output/monaco-flash.qcomflash.tar.gz
#
# NOTE: like flash-bootimage/flash-uki, this set does NOT include rootfs.img;
# the rootfs is the initramfs inside the UKI.
FLASH_LAVA_DIR           = $(CURDIR)/monaco/output/flash-lava
FLASH_LAVA_TARBALL       = $(CURDIR)/monaco/output/monaco-flash.qcomflash.tar.gz
FLASH_LAVA_YOCTO_TARBALL = $(CURDIR)/monaco/output/monaco-yocto.qcomflash.tar.gz
FLASH_LAVA_LAYOUT        = $(BLOBS_DIR)/rawprogram0.xml

# <partition>:<image> pairs that rawprogram.py writes into rawprogram0.xml.
FLASH_LAVA_PARTS = tz_a:tz.mbn tz_b:tz.mbn uefi_a:uefi.elf uefi_b:uefi.elf efi:efi.bin

# Job definitions submitted after packaging (override on the command line, e.g.
# make flash-lava FLASH_LAVA_JOB=path/to/your.yaml).
FLASH_LAVA_JOB       ?= $(CURDIR)/monaco/lava/flash-lava.yaml
FLASH_LAVA_YOCTO_JOB ?= $(CURDIR)/monaco/lava/flash-lava-yocto.yaml

.PHONY: flash-lava flash-lava-package flash-lava-yocto flash-lava-yocto-package

# flash-lava packages the tarball, then hands it to monaco/lava/submit.sh,
# which uploads it and flashes a lab board (monaco/lava/README.md). To only
# build the tarball without touching the lab, run flash-lava-package.
flash-lava: flash-lava-package
	$(CURDIR)/monaco/lava/submit.sh $(FLASH_LAVA_TARBALL) $(FLASH_LAVA_JOB)

flash-lava-package: $(BLOBS_STAMP)
	$(check-bootimage)
	$(check-uki)
	rm -rf $(FLASH_LAVA_DIR)
	@mkdir -p $(FLASH_LAVA_DIR)
	$(call resolve-files,$(FIREHOSE),$(FLASH_LAVA_DIR))
	cp $(TZ_MBN) $(FLASH_LAVA_DIR)/tz.mbn
	cp $(CURDIR)/monaco/output/uefi.elf $(CURDIR)/monaco/output/efi.bin $(FLASH_LAVA_DIR)/
	python3 $(CURDIR)/monaco/lava/rawprogram.py $(FLASH_LAVA_LAYOUT) \
		$(FLASH_LAVA_DIR)/rawprogram0.xml $(FLASH_LAVA_PARTS)
	printf '<?xml version="1.0" ?>\n<patches>\n</patches>\n' > $(FLASH_LAVA_DIR)/patch0.xml
	tar -czf $(FLASH_LAVA_TARBALL) -C $(FLASH_LAVA_DIR) .
	@echo ""
	@echo "LAVA flash tarball assembled: $(FLASH_LAVA_TARBALL)"
	@echo "  Contents (flat): firehose, rawprogram0.xml (tz, uefi, efi), empty patch0.xml,"
	@echo "                   tz.mbn, uefi.elf, efi.bin"

################################################################################
# flash-lava-yocto: Flash the COMPLETE Yocto release to a lab board via LAVA.
#
# The LAVA counterpart of 'flash-yocto', as flash-lava is of flash-bootimage +
# flash-uki: the whole $(YOCTO_FLASH) directory (boot firmware, CDT,
# partition table and rootfs.img, with every patch) tarred as-is.
# Output: monaco/output/monaco-yocto.qcomflash.tar.gz
################################################################################
flash-lava-yocto: flash-lava-yocto-package
	$(CURDIR)/monaco/lava/submit.sh $(FLASH_LAVA_YOCTO_TARBALL) $(FLASH_LAVA_YOCTO_JOB)

flash-lava-yocto-package:
	@if [ ! -f "$(YOCTO_FLASH)/$(FIREHOSE)" ]; then \
		echo "ERROR: Yocto flash image not found at $(YOCTO_FLASH)"; \
		echo "       Run 'make yocto' first to build the release image."; \
		exit 1; \
	fi
	@if [ ! -f "$(YOCTO_FLASH)/rootfs.img" ]; then \
		echo "ERROR: rootfs.img not found in $(YOCTO_FLASH)"; \
		echo "       The Yocto flash set is incomplete: re-run 'make yocto'."; \
		exit 1; \
	fi
	@mkdir -p $(CURDIR)/monaco/output
	tar -czf $(FLASH_LAVA_YOCTO_TARBALL) -C $(YOCTO_FLASH) .
	@echo "LAVA Yocto flash tarball assembled: $(FLASH_LAVA_YOCTO_TARBALL)"

################################################################################
# flash-lava-test: flash a lab board with this build and run the test plan
# monaco/lava/test-plan against it (qcom/lava/flash-lava-test.mk,
# qcom/lava/README.md).
#
# The rootfs is the initramfs in the UKI (efi.bin), which LAVA's overlay
# injection cannot reach, so the job rebuilds the UKI on the LAVA worker with
# the test overlay appended to the initramfs (the same ukify/mkfs.fat/mcopy
# recipe as 'uki'), puts it into a copy of the flash-lava tarball and flashes
# that. With no bootaa64.efi ingredient, the rebuilt UKI is also written as
# the removable-media boot entry, as the uki target does.
################################################################################
LAVA_DEVICE_TYPE        = monaco-arduino-monza
LAVA_QDL_STORAGE        = $(QDL_STORAGE)
LAVA_QDL_RAWPROGRAM     = rawprogram0.xml
LAVA_QDL_PATCH          = patch0.xml
LAVA_TEST_FLASH_TARGET  = flash-lava-package
LAVA_TEST_FLASH_TARBALL = $(FLASH_LAVA_TARBALL)
LAVA_TEST_UKI_IMAGE     = $(LINUX_IMAGE)
LAVA_TEST_UKI_DTB       = $(LINUX_DTB)
LAVA_TEST_UKI_INITRAMFS = $(BR_INITRAMFS)
LAVA_TEST_UKI_STUB      = $(UKI_STUB)
LAVA_TEST_UKI_BOOTAA64  =
LAVA_TEST_UKI_CMDLINE   = $(LINUX_CMDLINE)
LAVA_TEST_JOB_ARGS     += --firehose $(FIREHOSE) --efi-size $(EFI_BIN_SIZE)

include qcom/lava/flash-lava-test.mk
