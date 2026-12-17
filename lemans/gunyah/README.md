# Gunyah as the Lemans DRTM DLME

On `features/lemans/security/dtpm-drtm-gunyah` (`GUNYAH=y DRTM=y`, the
defaults), U-Boot starts the [Gunyah hypervisor](https://github.com/quic/gunyah-hypervisor)
through the Arm DRTM (DEN0113) dynamic launch, in place of the Xen of
`features/lemans/security/dtpm-drtm`. Gunyah measures the HLOS (Linux) into
PCR 19 before any VM runs and then boots it. The firmware is the same as
with Xen: TF-A BL31 with the DRTM service (`DRTM_SUPPORT=1`) under the SPMD,
and OP-TEE as the S-EL1 SPMC with its D-RTM TPM service.

```
XBL → U-Boot SPL → TF-A BL31 → OP-TEE → U-Boot proper
  → drtm launch (BL31: DCE, PCR 17/18 at locality 4)
    → dlme.img: trampoline → Gunyah (EL2)
        → PCR 19 at locality 2, locality 2 closed
        → resource manager → HLOS Linux (EL1)
```

## Sources

| Path (repo manifest) | Tree | Branch |
|---|---|---|
| `gunyah/hyp` | gunyah-hypervisor, with the `lemans` platform | `features/lemans/drtm` |
| `gunyah/resource-manager` | gunyah-resource-manager, with the `lemans` platform | `features/lemans/drtm` |
| `gunyah/musl-c-runtime` | gunyah-c-runtime as released | `develop` |
| `gunyah/support-scripts` | gunyah-support-scripts as released (its QCBOR patch) | `develop` |

Override the paths with `GUNYAH_PATH`, `GUNYAH_RM_PATH`, `GUNYAH_CRT_PATH`
and `GUNYAH_SUPPORT_PATH`.

## Building

`make all` (through `uki`) builds everything, the same way as the Xen boot.
These are the Gunyah steps it runs:

| Target | Does | Output |
|---|---|---|
| `gunyah-toolchain` | runs `lemans/gunyah/build-toolchain.sh`, which builds what is missing (`gunyah` runs it first) | `$(ROOT)/toolchains/gunyah/{llvm,sysroot,venv}` |
| `gunyah` | builds the hypervisor (`platform=lemans featureset=gunyah-baseline quality=$(GUNYAH_QUALITY)`), the resource manager and the C runtime out of tree, and packages them | `$(ROOT)/out/gunyah/hypvm.bin` |
| `dlme` | packs `dlme.img` with `lemans/dlme/mkdlme-gunyah.py`, copies it to `efi.bin`, and predicts the PCRs with `lemans/dlme/dlme-pcr.py` | `lemans/output/dlme.img`, `lemans/output/dlme-pcr.txt` |

`build-toolchain.sh` follows gunyah-support-scripts, but uses the LLVM
release binaries (`LLVM_VERSION`, default 22.1.0) instead of building LLVM.
It adds to them:
- a musl v1.1.24 libc, built with `$(AARCH64_CROSS_COMPILE)gcc`;
- the aarch64 compiler-rt builtins;
- a sysroot with libfdt v1.6.1 and the QCBOR v1.2 decoder, patched for
  Gunyah;
- a venv with lark-parser, CT3 (Cheetah; Cheetah3 3.2.6 breaks on
  Python 3.12) and pyelftools. It is rebuilt when these pins change.

Host tools: `cmake`, `ninja`, `curl`, `python3-venv`, `dtc` and `fdtput`.

`GUNYAH_QUALITY=debug` (the default) keeps Gunyah's log on the UART.

## DLME layout

`dlme.img` is loaded at `DLME_BASE` (0x180000000). The layout below is fixed
by Gunyah's `config/platform/lemans.conf`; keep it in step with
`mkdlme-gunyah.py`.

| Offset | Address | Content |
|---|---|---|
| 0 | 0x180000000 | trampoline (`tramp.S`, `DLME_DT_OFF=0x4000000`): x0 = the HLOS DT, jumps to Gunyah |
| 0x200000 | 0x180200000 | `hypvm.bin` (`PLATFORM_LMA_BASE`) |
| 0x800000 | 0x180800000 | root VM: the resource manager and its C runtime (`PLATFORM_ROOTVM_LMA_BASE`, 8 MiB) |
| 0x1000000 | 0x181000000 | Gunyah heaps and trace buffer, up to the end of the carve-out at 0x184000000 |
| 0x4000000 | 0x184000000 | HLOS device tree (`HLOS_DT_BASE`) |
| 0x4200000 | 0x184200000 | HLOS `Image`, run in place (`HLOS_ENTRY_POINT`) |
| above the Image's `image_size`, 2 MiB aligned | | Buildroot initramfs |

Everything up to the initramfs is zeros in the file and is part of the PCR
18 measurement. The image must end below `DLME_DATA_OFF` (256 MiB); the
build checks this.

The HLOS device tree is the EVK's `lemans-evk-el2.dtb` with these changes:
- `/memory` is set to `DLME_BANKS` less the carve-out
  0x180000000–0x184000000.
- `/chosen/bootargs` is `GUNYAH_HLOS_CMDLINE`.
- `/chosen/linux,initrd-{start,end}` point at the initramfs.
- `/chosen/gunyah,hlos-kernel-size` is the size of the `Image` file, which
  is the range Gunyah measures.

## Measurement (PCR 19)

Gunyah measures the HLOS in `soc_lemans_drtm_measure_hlos()`
(`hyp/platform/soc_lemans/src/drtm.c`). It runs on the `rootvm_init_late`
event at the last priority, before any VM runs:

1. It reads `/chosen` from the HLOS device tree.
2. It sends three SHA-256 events to the OP-TEE D-RTM TPM service (FF-A
   endpoint 0x8100, sender ID 0) to extend PCR 19 at locality 2:
   - the kernel file;
   - the initramfs (zeros when there is none);
   - the command line, without its NUL.
3. It closes locality 2 (DRTM `CLOSE_LOCALITY`).
4. It checks that the service now refuses a locality 2 event, and panics
   otherwise.

The UART log shows `DRTM: PCR 19 ...` lines with the digests, followed by
`DRTM: TPM locality 2 closed`.

`dlme-pcr.py` replays PCRs 17, 18 and 19 in both banks from the same
objects. To check a boot, compare `lemans/output/dlme-pcr.txt` with
`tpm2_pcrread sha256:17,18,19 sha384:17,18,19` on the board, which is what
`lemans/lava/flash-lava-gunyah.yaml` prints.

## HLOS

Gunyah's resource manager creates the HLOS VM:
- **Memory:** the HLOS gets all the RAM outside the carve-out, identity
  mapped, plus the device memory. The resource manager keeps the carve-out
  out of it (`PLATFORM_HLOS_CARVEOUT_BASE` in its `config/platform/lemans.conf`).
- **Interrupts:** SPIs up to 991 are passed through; the resource manager
  uses 992 and up for virtual IRQs.
- **SMCs:** Gunyah passes the HLOS's SiP SMCs and FF-A calls through to
  EL3, so Linux reaches OP-TEE with `ARM_FFA_TRANSPORT` as FF-A endpoint 0,
  which the OP-TEE dTPM mediator accepts.
- **Console:** `ttyMSM0`. Gunyah and the resource manager write to the
  same GENI UART; the resource manager stops writing to it before the HLOS
  starts.
- **Reset and power-off:** the HLOS's PSCI `SYSTEM_RESET`, `SYSTEM_RESET2`
  and `SYSTEM_OFF` go to the firmware, so `reboot` and `poweroff` work as
  without a hypervisor.
- **Boot seed:** Gunyah seeds its PRNG from the SoC TRNG before its UART is
  up. A word the TRNG does not deliver in time is taken from the counter,
  so a disabled TRNG weakens the seed instead of hanging the boot silently.
- **Idle:** the command line has `cpuidle.off=1`, because Gunyah's lemans
  platform offers no PSCI power-down states.

## Limitations

- Gunyah does not check memory ownership on the FF-A memory sharing calls
  it passes through. The HLOS is trusted with them, as dom0 is under Xen.
- The HLOS drives the SMMUs, so device DMA is not confined away from the
  carve-out. This matches dom0 under Xen.
- The HLOS can reach the per-core ETMs. Gunyah's `vetm_null` only covers
  other VMs.
- The HLOS takes all free RAM, so no memory is left for other VMs.
- The DRTM SMCs are not forwarded from the HLOS: it cannot relaunch.
- `DLME_BANKS` is listed both in `lemans.mk` and in Gunyah's
  `hyp/platform/soc_lemans/src/boot.c`. A board with another memory size
  needs both changed. The carve-out base 0x180000000 is in `lemans.mk`
  (`DLME_BASE`), Gunyah's and the resource manager's
  `config/platform/lemans.conf`.
- The HLOS device tree must stay under 1 MiB, the resource manager's
  `PLATFORM_HLOS_DT_MAX_SIZE` (the EVK's is about 200 KiB);
  `mkdlme-gunyah.py` only checks that it fits below the kernel (2 MiB).
- The HLOS gets no PSCI power-down states, so it boots with
  `cpuidle.off=1`.
- Not yet run on hardware.
- `flash-lava-test` rebuilds the plain UKI, so it does not exercise the
  launch.
