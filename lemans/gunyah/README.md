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
| `gunyah/hyp` | gunyah-hypervisor, with the `lemans` platform | `develop` (github.com/ldts) |
| `gunyah/resource-manager` | gunyah-resource-manager, with the `lemans` platform | `develop` (github.com/ldts) |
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
`tpm2_pcrread sha256:17,18,19+sha384:17,18,19` on the board, which is what
`lemans/lava/flash-lava-gunyah.yaml` prints.

## HLOS

Gunyah's resource manager creates the HLOS VM:
- **Memory:** the HLOS gets all the RAM outside the carve-out, identity
  mapped, plus the device memory. The resource manager keeps the carve-out
  out of it (`PLATFORM_HLOS_CARVEOUT_BASE` in its `config/platform/lemans.conf`).
- **Devices:** the HLOS gets the SoC's MMIO, all below 4 GiB (the PCIe
  windows included), and the holes in the low DDR, identity mapped as
  Device memory (`hyp/platform/soc_lemans/src/memory_layout.c`). Nothing
  above 4 GiB is mapped as a device: the resource manager places the
  HLOS's virtual devices, such as the PV time page at 0x800000000, in the
  free IPA space there.
- **Interrupts:** SPIs up to 991 are passed through; the resource manager
  uses 992 and up for virtual IRQs. The EVK's device tree uses SPIs up to
  INTID 990, and no extended SPIs.
- **SErrors:** the HLOS handles them (`hlos_handles_ras`), since it owns the
  devices that raise them; Gunyah logs where each one was taken.
- **Stolen time:** Gunyah offers the HLOS Arm PV time
  (`arm-pv: using stolen time PV`).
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
- **Early console:** the command line has `earlycon`, so a fault before the
  console driver probes shows on the UART.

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
- `flash-lava-test` rebuilds the plain UKI, so it does not exercise the
  launch.

## Tested on the EVK

`FLASH_LAVA_CONNECT=0 make flash-lava LOCALVERSION=-gunyah` runs
`lemans/lava/flash-lava-gunyah.yaml` on a LAVA IQ-9075 EVK: it flashes the
image, waits for the Buildroot login and reads PCRs 17-19. LAVA job 729459
(gunyah/hyp `c0bb82f`, gunyah/resource-manager `c2c808f`) passed; its
UART log, shortened:

```
DRTM: launching DLME at 0x180000000
[HYP] CPU 0: MIDR 0x410fd4b2
[HYP] Hypervisor cold boot, version: gunyah-c0bb82f debug
[HYP] DRTM: FF-A version 0x10002
[HYP] DRTM: PCR 19 kernel: 0
[HYP] DRTM: PCR 19 initrd: 0
[HYP] DRTM: PCR 19 cmdline: 0
[HYP] DRTM: TPM locality 2 closed
[RM]Init completed, disabling UART
[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x410fd4b2]
[    0.008352] arm-pv: using stolen time PV
[HYP] secondary cpu (1) cold boot   ... up to (7)
[    4.901925] optee: initialized driver
buildroot login:
```

All eight cores come up, OP-TEE is reached over FF-A, `/dev/tpm0` and
`/dev/tpmrm0` are there, and the six PCRs read on the board are those of
`dlme-pcr.txt`.

The first runs needed four Gunyah fixes:

| Job | Failure | Fix |
|---|---|---|
| 729415 | `No spectre-BHB mitigation registered for unknown core`: the cores are Cortex-A78C (MIDR 0x410fd4b2), the DT says `qcom,kryo` | `config/arch/cortex-a78ae.conf` lists the A78, A78AE and A78C; Gunyah logs each core's MIDR first |
| 729425 | `SError received on CPU 0` then `No vCPUs found for SError inject` as the HLOS started | the HLOS is the SError handler; Gunyah logs where the SError was taken |
| 729433 | the HLOS panicked on an SError in `stolen_time_cpu_online`: the PV time page was in a range mapped to the HLOS as a device | the HLOS only gets the real device ranges |
| 729449 | boots to login; `tpm2_pcrread` usage error | the job joins the banks with `+` |

These kernel messages also appear under Gunyah, and are expected:
- `ARM FF-A: Notification setup failed -95`: OP-TEE offers no FF-A
  notifications;
- `optee: api uid mismatch` and `probe with driver optee failed with
  error -22`: the SMC probe fails, then the FF-A one succeeds (`optee:
  initialized driver`);
- `kvm [1]: HYP mode not available`: Linux runs at EL1;
- `CPUidle PSCI: Failed to create psci-cpuidle device`: `cpuidle.off=1`.

The missing ath11k, Bluetooth and GPU firmware and `regulatory.db` come
from the rootfs. `qcom-ethqos ... cannot attach to PHY` (the 2500base-x
validation) is not yet explained: the native boot it was compared with
never brought eth0 up.
