# U-Boot boot script on the ESP (boot.scr, run by the script bootmeth of
# bootflow scan): load gunyah.img to the base the Gunyah lemans platform is
# linked for and start it as an arm64 Image. Gunyah does not use the device
# tree U-Boot passes; the HLOS one is inside gunyah.img.
setenv gunyah_addr_r @GUNYAH_BASE@
echo "Gunyah: loading ${prefix}gunyah.img from ${devtype} ${devnum}:${distro_bootpart}"
if load ${devtype} ${devnum}:${distro_bootpart} ${gunyah_addr_r} ${prefix}gunyah.img; then
	booti ${gunyah_addr_r} - ${fdtcontroladdr}
fi
echo "Gunyah: boot failed"
