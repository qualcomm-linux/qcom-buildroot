#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""mkdlme-gunyah.py <out> <tramp.bin> <host.dtb> <hypvm.bin> <Image> <initrd>
<base> <HLOS cmdline> <memory banks "addr:size,...">

Pack the DRTM DLME image for Gunyah: the trampoline, Gunyah (hypvm.bin: the
hypervisor with the resource manager and its C runtime), the HLOS device tree,
the HLOS kernel and its initramfs, laid out for the load address <base> as
the Gunyah lemans platform (config/platform/lemans.conf) expects them:

  +0x0          trampoline (enters Gunyah, x0 = the HLOS device tree)
  +0x200000     hypvm.bin, then zeros: Gunyah's data, the root VM and the
                heaps up to the end of the carve-out (CARVEOUT)
  +0x4000000    HLOS device tree (HLOS_DT_BASE)
  +0x4200000    HLOS kernel, run in place (HLOS_ENTRY_POINT)
  2 MiB above the kernel's image_size: the initramfs

The device tree's /memory is the banks less the carve-out, its /chosen
carries the HLOS command line, the initramfs and gunyah,hlos-kernel-size, the
size of the kernel file Gunyah measures into PCR 19. The DCE measures the
whole file into PCR 18."""
import os
import struct
import subprocess
import sys
import tempfile

out, tramp, dtb, hyp, image, initrd = sys.argv[1:7]
base = int(sys.argv[7], 0)
cmdline, banks = sys.argv[8:10]
M2 = 0x200000
up = lambda v, a: (v + a - 1) & ~(a - 1)

hyp_off = M2
CARVEOUT = 0x4000000
dt_off = CARVEOUT
img_off = CARVEOUT + M2
img = open(image, "rb").read()
# arm64 Image header: image_size (le64 at 16) covers the kernel's bss, which
# the kernel clears when it runs in place, so the initramfs goes above it
if img[56:60] != b"ARM\x64":
    sys.exit("mkdlme-gunyah.py: %s is not an arm64 Image" % image)
img_size = max(len(img), struct.unpack_from("<Q", img, 16)[0])
rd_off = up(img_off + img_size, M2)
# padded to a 2 MiB multiple
end = up(rd_off + os.path.getsize(initrd), M2)

if os.path.getsize(hyp) > CARVEOUT - hyp_off:
    sys.exit("mkdlme-gunyah.py: %s does not fit the carve-out" % hyp)


def fdtput(f, *a):
    subprocess.run(["fdtput", f] + list(a), check=True)


def cells(v):
    return ["%#x" % (v >> 32), "%#x" % (v & 0xffffffff)]


with tempfile.TemporaryDirectory() as t:
    d = os.path.join(t, "hlos.dtb")
    # room for the new properties
    subprocess.run(["dtc", "-I", "dtb", "-O", "dtb", "-p", "4096", "-o", d, dtb],
                   check=True, stderr=subprocess.DEVNULL)
    reg = []
    lo, hi = base, base + CARVEOUT
    for b in banks.split(","):
        a, s = (int(x, 0) for x in b.split(":"))
        for ra, rs in ((a, min(a + s, lo) - a), (max(a, hi), a + s - max(a, hi))):
            if rs > 0:
                reg += cells(ra) + cells(rs)
    nodes = subprocess.run(["fdtget", "-l", d, "/"], check=True,
                           capture_output=True, text=True).stdout.split()
    for n in nodes:
        if n.startswith("memory"):
            subprocess.run(["fdtput", "-r", d, "/" + n], check=True)
    fdtput(d, "-c", "/memory@80000000")
    fdtput(d, "-t", "s", "/memory@80000000", "device_type", "memory")
    fdtput(d, "-t", "x", "/memory@80000000", "reg", *reg)
    if "chosen" not in nodes:
        fdtput(d, "-c", "/chosen")
    fdtput(d, "-t", "s", "/chosen", "bootargs", cmdline)
    fdtput(d, "-t", "x", "/chosen", "linux,initrd-start", *cells(base + rd_off))
    fdtput(d, "-t", "x", "/chosen", "linux,initrd-end",
           *cells(base + rd_off + os.path.getsize(initrd)))
    fdtput(d, "-t", "x", "/chosen", "gunyah,hlos-kernel-size", *cells(len(img)))
    dt = open(d, "rb").read()

if len(dt) > img_off - dt_off:
    sys.exit("mkdlme-gunyah.py: device tree too big (%d bytes)" % len(dt))
blob = bytearray(end)
blob[0:os.path.getsize(tramp)] = open(tramp, "rb").read()
blob[dt_off:dt_off + len(dt)] = dt
for off, data in ((hyp_off, open(hyp, "rb").read()), (img_off, img),
                  (rd_off, open(initrd, "rb").read())):
    blob[off:off + len(data)] = data
open(out, "wb").write(blob)
print("dlme.img base %#x size %#x: gunyah %#x dt %#x Image %#x initrd %#x" %
      (base, end, hyp_off, dt_off, img_off, rd_off))
