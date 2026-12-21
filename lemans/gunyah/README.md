# Gunyah on the Lemans EVK

On `features/lemans/hyp/gunyah`, the open boot firmware of `main` starts the
[Gunyah hypervisor](https://github.com/quic/gunyah-hypervisor), with its
resource manager, and Gunyah boots Linux (the HLOS) to the Buildroot shell.
OP-TEE runs as the FF-A S-EL1 SPMC under the TF-A SPMD. Gunyah passes the
HLOS's FF-A and SiP calls through to EL3, so Linux reaches OP-TEE over FF-A
(`ARM_FFA_TRANSPORT`).

```
XBL → U-Boot SPL → TF-A BL31 (SPMD) → OP-TEE (S-EL1 SPMC) → U-Boot proper
  → bootflow scan: boot.scr on the ESP → booti gunyah.img
    → Gunyah (EL2) → resource manager → HLOS Linux (EL1)
```

## Sources

| Path (repo manifest) | Tree | Branch |
|---|---|---|
| `arm-trusted-firmware` | qcom-next with OP-TEE as the S-EL1 SPMC (SPMC manifest built into BL31, as U-Boot SPL loads BL31 without TF-A BL2) | `features/lemans/hyp/gunyah` (github.com/ldts) |
| `gunyah/hyp` | gunyah-hypervisor, with the `lemans` platform | `to-up/platform/lemans` (github.com/ldts) |
| `gunyah/resource-manager` | gunyah-resource-manager, with the `lemans` platform | `to-up/platform/lemans` (github.com/ldts) |
| `gunyah/musl-c-runtime` | gunyah-c-runtime as released | `develop` |
| `gunyah/support-scripts` | gunyah-support-scripts as released (its QCBOR patch) | `develop` |

Override the Gunyah paths with `GUNYAH_PATH`, `GUNYAH_RM_PATH`,
`GUNYAH_CRT_PATH` and `GUNYAH_SUPPORT_PATH`.

## Building

`make bootimage` builds the firmware and `make uki` (or `make all`) the
ESP, `efi.bin`. These are the Gunyah steps `uki` runs:

| Target | Does | Output |
|---|---|---|
| `gunyah-toolchain` | runs `lemans/gunyah/build-toolchain.sh`, which builds what is missing (`gunyah` runs it first) | `$(ROOT)/toolchains/gunyah/{llvm,sysroot,venv}` |
| `gunyah` | builds the hypervisor (`platform=lemans featureset=gunyah-baseline quality=$(GUNYAH_QUALITY)`), the resource manager and the C runtime out of tree, and packages them | `$(ROOT)/out/gunyah/hypvm.bin` |
| `gunyah-img` | packs `gunyah.img` with `lemans/gunyah/mkgunyah.py` and copies it, with `boot.scr`, to `efi.bin` | `lemans/output/gunyah.img` |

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

## Boot

The ESP has no `EFI/BOOT/bootaa64.efi`: U-Boot's `bootflow scan` tries the
EFI bootmeth before the script one, and would boot it instead of Gunyah. It
finds `boot.scr` (`lemans/gunyah/boot.cmd`) instead, which loads
`gunyah.img` to 0x180000000 and runs `booti` on it. `gunyah.img` starts with
an arm64 Image header (`head.S`), so `booti` enters it in place, at EL2 with
the MMU and caches off, and its first instruction branches to Gunyah.

`EFI/Linux/uki.efi`, the native boot of `main`, stays on the ESP. To boot it
by hand from the U-Boot prompt:

```
load scsi 0:<ESP> ${kernel_addr_r} EFI/Linux/uki.efi; bootefi ${kernel_addr_r}
```

Under this firmware OP-TEE is only reachable over FF-A, so the native boot
needs `ARM_FFA_TRANSPORT` too, which the kernel has.

## gunyah.img layout

`gunyah.img` is loaded at 0x180000000 (`GUNYAH_BASE`). The layout below is
fixed by Gunyah's `config/platform/lemans.conf`; keep it in step with
`mkgunyah.py`.

| Offset | Address | Content |
|---|---|---|
| 0 | 0x180000000 | arm64 Image header (`head.S`); `image_size` is the whole image |
| 0x200000 | 0x180200000 | `hypvm.bin` (`PLATFORM_LMA_BASE`) |
| 0x800000 | 0x180800000 | root VM: the resource manager and its C runtime (`PLATFORM_ROOTVM_LMA_BASE`, 8 MiB) |
| 0x1000000 | 0x181000000 | Gunyah heaps and trace buffer, up to the end of the carve-out at 0x184000000 |
| 0x4000000 | 0x184000000 | HLOS device tree (`HLOS_DT_BASE`) |
| 0x4200000 | 0x184200000 | HLOS `Image`, run in place (`HLOS_ENTRY_POINT`) |
| above the Image's `image_size`, 2 MiB aligned | | Buildroot initramfs |

The HLOS device tree is the EVK's `lemans-evk-el2.dtb` with these changes:
- `/memory` is set to `GUNYAH_BANKS` less the carve-out
  0x180000000–0x184000000.
- `/chosen/bootargs` is `GUNYAH_HLOS_CMDLINE`.
- `/chosen/linux,initrd-{start,end}` point at the initramfs.

## HLOS

Gunyah's resource manager creates the HLOS VM:
- **Memory:** the HLOS gets all the RAM outside the carve-out, identity
  mapped, plus the device memory.
- **Devices:** the HLOS gets the SoC's MMIO below 4 GiB and the holes in
  the low DDR, identity mapped as Device memory. The resource manager
  places the HLOS's virtual devices, such as the PV time page, in the free
  IPA space above 4 GiB.
- **Interrupts:** SPIs up to 991 are passed through; the resource manager
  uses 992 and up for virtual IRQs.
- **SErrors:** the HLOS handles them, since it owns the devices that raise
  them.
- **SMCs:** Gunyah passes the SiP SMCs and FF-A calls through to EL3.
- **Console:** `ttyMSM0`. Gunyah and the resource manager write to the
  same GENI UART; the resource manager stops writing to it before the HLOS
  starts.
- **Reset and power-off:** PSCI `SYSTEM_RESET`, `SYSTEM_RESET2` and
  `SYSTEM_OFF` go to the firmware.
- **Idle:** the command line has `cpuidle.off=1`, because Gunyah's lemans
  platform offers no PSCI power-down states.
- **Early console:** the command line has `earlycon`.

## Limitations

- Gunyah does not check memory ownership on the FF-A memory sharing calls
  it passes through: the HLOS is trusted with them.
- The HLOS drives the SMMUs, so device DMA is not confined away from the
  carve-out.
- The HLOS takes all free RAM, so no memory is left for other VMs.
- `GUNYAH_BANKS` is listed both in `lemans.mk` and in Gunyah's
  `hyp/platform/soc_lemans/src/boot.c`. A board with another memory size
  needs both changed.
- A saved U-Boot environment keeps its own `bootcmd`; the default one runs
  `bootflow scan`.
- `flash-lava-test` rebuilds the plain UKI ESP, so it does not exercise
  Gunyah.

## Testing on LAVA

`FLASH_LAVA_CONNECT=0 make flash-lava` runs
`lemans/lava/flash-lava-gunyah.yaml` on a LAVA IQ-9075 EVK: it flashes the
image, waits for the Buildroot login and checks that Linux runs at EL1
(`kvm [1]: HYP mode not available`) with Gunyah's PV time and reached OP-TEE
over FF-A. Job 734819 passed on this branch.
