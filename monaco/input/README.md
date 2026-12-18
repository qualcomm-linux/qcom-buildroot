# monaco/input: pre-built and flash input files

This directory holds files the build does not produce and that must be placed
here manually before use.

## tz.mbn

XBL authenticates the TZ image with the QTI authenticator even with secure
boot disabled, so the TF-A BL2 needs a QTI signature; a qtestsign signature
is not accepted on Monaco. `make sign-bl2` (run by `make tfa` when
`CASS_CAPABILITY` is set) adds the SWIV segment and signs it through the QTI
remote signing service into `monaco/output/tz.mbn` (see
`monaco/security/README.txt`). Without access to that service, place a
QTI-signed `tz.mbn` here: the flash targets use `monaco/output/tz.mbn` when it
exists and this file otherwise. BL2 loads BL31, OP-TEE and U-Boot from the FIP
in the uefi partition; sign a new tz.mbn whenever the TF-A tree changes.

## u-boot-spl.mbn

With `TZ_IMAGE=u-boot-spl`, U-Boot SPL is the TZ image instead of BL2 and
needs the same QTI signature: `make sign-spl` (run by `make tfa
TZ_IMAGE=u-boot-spl` when `CASS_CAPABILITY` is set) signs it into
`monaco/output/u-boot-spl.mbn`; without access to the signing service, place a
QTI-signed `u-boot-spl.mbn` here. SPL loads BL31, OP-TEE and U-Boot from the
FIT in the uefi partition, which only carries a qtestsign signature, so the
signed SPL only has to change with the U-Boot SPL tree.

## Flash dependencies

`flash-bootimage` and `flash-uki` write only the tz, uefi and efi partitions,
by name, so besides the build outputs they need just the eMMC firehose
programmer, `prog_firehose_ddr.elf`. They and `flash-lava-package` resolve it
in priority order:

1. `monaco/input/`: manually placed
2. the Yocto deploy directory
   (`yocto/build/tmp/deploy/images/ventuno-q/core-image-base-ventuno-q.rootfs.qcomflash/`)
3. `monaco/blobs/`: populated by `make fetch-blobs`

The target exits with an error naming the missing file if none of the three
locations has it.

**Fast (minutes):** `make fetch-blobs` downloads the QCS8300 boot binaries
00154 from the Qualcomm Software Center and keeps their firehose programmer,
then installs [qcom-ptool](https://github.com/qualcomm-linux/qcom-ptool) into
a local venv and generates the `qcs8275-monza` eMMC layout
(`rawprogram0.xml`, used by `flash-lava`) into `monaco/blobs/`.

**Slow (hours):** `make yocto` builds the meta-qcom-arduino `ventuno-q` image;
its deploy directory carries the firehose too.
