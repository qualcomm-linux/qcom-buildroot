/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Head of dlme.img. The DRTM DCE enters the DLME at EL2 with the MMU and
 * caches off, x0 = DLME region base and x1 = DLME data offset. Xen's arm64
 * entry follows the Linux boot protocol: x0 = its device tree, x1-x3 = 0.
 * mkdlme.py puts the device tree at +0x1000 and Xen at +0x200000;
 * mkdlme-gunyah.py puts Gunyah at +0x200000 and the HLOS device tree at
 * DLME_DT_OFF (Gunyah takes x0-x3 as its KASLR seed only). Both offsets
 * are 4 KiB aligned and the image is loaded 4 KiB aligned, so adrp reaches
 * them.
 */
#ifndef DLME_DT_OFF
#define DLME_DT_OFF	0x1000
#endif
	.text
	.globl	_start
_start:
	adrp	x0, _start + DLME_DT_OFF
	mov	x1, xzr
	mov	x2, xzr
	mov	x3, xzr
	b	_start + 0x200000
