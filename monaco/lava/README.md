# Flashing an Arduino VENTUNO Q board via LAVA

These job definitions flash a **remote** Arduino VENTUNO Q
(`monaco-arduino-monza`) in the LAVA lab (`lava.infra.foundries.io`) instead
of running `qdl` over USB against a board on your desk. The lab boards are not
USB-reachable, so LAVA fetches a flat flash tarball over HTTP onto its worker
and runs `qdl` there (`deploy: to: qdl` + `boot: method: qdl`,
`storage: emmc`).

Three jobs, mirroring the local USB flash paths:

| Job YAML | `make` target | Flashes | rootfs | Runs |
|---|---|---|---|---|
| `flash-lava.yaml` | `make flash-lava` | loader + kernel (tz_a/tz_b, uefi_a/uefi_b, efi) | initramfs in the UKI | boot to the Buildroot shell |
| `flash-lava-yocto.yaml` | `make flash-lava-yocto` | complete Yocto release (whole eMMC + patches) | `rootfs.img` | boot to the Yocto login |
| generated from `test-plan` | `make flash-lava-test` | loader + kernel | UKI rebuilt with the test overlay | the test-definitions suite |

`flash-lava` = `flash-bootimage` + `flash-uki` combined; `flash-lava-yocto` is
the LAVA counterpart of `flash-yocto`. The VENTUNO Q boots from eMMC. Locally,
qdl writes the images by partition name; LAVA passes qdl rawprogram files
instead, so `flash-lava-package` writes a `rawprogram0.xml` with only those
partitions (`rawprogram.py`, at the sectors of the eMMC layout that
`make fetch-blobs` generates) and an empty `patch0.xml`. The partition table,
XBL and the rest of the boot firmware stay as they are.

## Quick start

```sh
make flash-lava          # loader + kernel     -> upload, submit, monitor
make flash-lava-yocto    # full Yocto release  -> upload, submit, monitor
make flash-lava-test     # loader + kernel + the test plan (qcom/lava/README.md)
```

`make flash-lava` needs `monaco/output/uefi.elf` and a QTI-signed `tz.mbn`
(`monaco/output/` from `make sign-bl2`, or `monaco/input/`), and
`monaco/output/efi.bin`; it fetches the firehose and the eMMC layout
(`make fetch-blobs`) on demand. To only build the tarball, run
`make flash-lava-package` / `make flash-lava-yocto-package`.

`submit.sh` mints an upload URL through the LAVA MCP (with the `claude` CLI),
uploads the tarball, then either opens an interactive session on a reserved
board (`qcom/lava/connect.sh`) or submits a one-shot flash job and follows it
(`FLASH_LAVA_CONNECT=0`, the default without a terminal). It needs `jq` and a
LAVA API token, read from `~/.claude.json` or `$LAVA_TOKEN`; see
`kodiak/lava/README.md` for generating a token and for submitting by hand over
the REST API. Override the submitted job with `FLASH_LAVA_JOB=` /
`FLASH_LAVA_YOCTO_JOB=`.

## The `path:` note

`make flash-lava` and `make flash-lava-yocto` build FLAT tarballs (files at the
root), so the jobs leave `path:` unset. Yocto's own
`core-image-base-ventuno-q.rootfs.qcomflash.tar.gz` is nested under a
directory: set `path:` (and `rootfs_image:`) to that directory to flash it.

## Login

The Buildroot initramfs logs in as `root` without a password at
`buildroot login:`.
