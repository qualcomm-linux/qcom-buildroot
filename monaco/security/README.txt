Security assets for the sign-bl2 and sign-spl targets.

swiv_build_utility.py
─────────────────────
Adds the SW image version (SWIV) segment that XBL expects in the TZ image.
Arguments: the output ELF, the input ELF and the chipset, which selects the
address of the SWIV segment. It is lemans/security/swiv_build_utility.py with
a "monaco" case (0x1C041000, after the monitor pIMEM code and the debug policy
page, as in the QCS8300 TZ release image).

BL2 (tz.mbn)
────────────
XBL checks the QTI signature of the TZ image on Monaco even with secure boot
disabled, so a qtestsign signature is not accepted. sign-bl2 adds the SWIV
segment to the freshly built BL2, then signs it with sectools through the QTI
remote signing service (CASS):

    python3 monaco/security/swiv_build_utility.py \
        monaco/output/bl2-swiv.elf <TF-A build>/bl2/bl2.elf monaco

    sectools secure-image monaco/output/bl2-swiv.elf \
        --outfile monaco/output/tz.mbn --image-id TZ \
        --security-profile $(TZ_PROFILE) \
        --qti --sign --signing-mode QTI-REMOTE ...

sectools with QTI-REMOTE, the Monaco TZ security profile and a CASS capability
come with a Qualcomm signing account; none of them is checked in here. Without
them, place a QTI-signed tz.mbn in monaco/input/.

sign-spl does the same for U-Boot SPL (TZ_IMAGE=u-boot-spl) into
monaco/output/u-boot-spl.mbn.

    make tfa           # build BL2 and the FIP; signs BL2 if CASS_CAPABILITY is set
    make sign-bl2      # sign the already-built BL2 explicitly
    make sign-spl      # sign the already-built U-Boot SPL explicitly
