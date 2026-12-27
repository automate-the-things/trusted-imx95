# Deploy the OEI joined with its memory training firmware, the file imx-boot packs.
do_deploy:append() {
    install -m 0644 ${BOOT_STAGING}/m33-oei-ddrfw.bin ${DEPLOYDIR}/${BOOT_TOOLS}
}
