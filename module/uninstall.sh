#!/system/bin/sh
# Run by the root manager when the module is removed. The mounts are per-boot only, so after the reboot the stock
# files are back; this deletes the patched copies kept outside the module dir (see common.sh, DATADIR).
rm -rf /data/adb/yaap_lhdc
