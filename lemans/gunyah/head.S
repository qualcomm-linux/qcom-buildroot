/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * The first 4 KiB of gunyah.img: an arm64 Linux Image header, so that U-Boot
 * proper starts the image with 'booti' (at EL2, MMU and caches off), whose
 * first instruction branches to Gunyah's entry at +2 MiB (PLATFORM_LMA_BASE).
 * Gunyah takes its boot seed from the SoC TRNG, not from x0-x3.
 *
 * mkgunyah.py fills in image_size with the size of the whole image, so that
 * U-Boot keeps it reserved. The flags (bit 3) let the image run where it is
 * loaded, so booti does not move it.
 */
	.text
	.globl	_start
_start:
	b	_start + 0x200000	/* code0 */
	.long	0			/* code1 */
	.quad	0			/* text_offset */
	.quad	0			/* image_size, set by mkgunyah.py */
	.quad	0x8			/* flags: LE, 2 MiB aligned base anywhere */
	.quad	0, 0, 0			/* res2-res4 */
	.ascii	"ARM\x64"		/* magic */
	.long	0			/* res5 */
