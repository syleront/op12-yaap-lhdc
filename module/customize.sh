# Install script, sourced by the KernelSU / Magisk / APatch installer ($MODPATH = new module dir).
# Runs the same preparation as at boot (into /data/adb/yaap_lhdc/cache), so a ROM it can't handle is refused now.
MODDIR=$MODPATH
. $MODPATH/common.sh

[ "$BOOTMODE" = true ] || abort "! Install from the root manager app (recovery is not supported)"
[ "$ARCH" = arm64 ] || abort "! arm64 only"
set_perm $BIN 0 0 0755
ui_print "- ROM: $(getprop ro.build.fingerprint)"
if [ -f /dev/yaap_lhdc.state ] && grep -q '^active' /dev/yaap_lhdc.state; then
    # updating while the module is mounted: the files at the targets are ours; the next boot prepares again
    ui_print "- The module is active now; the ROM's files are checked again at the next boot"
else
    APC_TARGET=$(find_policy) || abort "! No audio policy file found"
    mounted_over $LIB_TARGET && abort "! Something is already mounted over $LIB_TARGET (reboot first)"
    mounted_over $APC_TARGET && abort "! Something is already mounted over $APC_TARGET (reboot first)"
    mounted_over $HAL_TARGET && abort "! Something is already mounted over $HAL_TARGET (reboot first)"
    prep_lib $LIB_TARGET || abort "! $REASON. Nothing installed"
    if [ $LIB_MODE = patched ]; then
        ui_print "- Bluetooth stack: LHDC switch-off found and patched in a copy"
        ui_print "  ($LIB_INFO)"
    else
        ui_print "- Bluetooth stack: LHDC already built in, no patch needed"
    fi
    prep_apc $APC_TARGET || abort "! $REASON. Nothing installed"
    ui_print "- Audio policy: $APC_TARGET + software A2DP output for LHDC"
    prep_hal || abort "! $REASON. Nothing installed"
    ui_print "- Audio HAL: OxygenOS audio.bluetooth_qti for the LHDC output (vendor libs match)"
fi
ui_print "- Reboot to activate. Every boot it re-checks the ROM's files; after a"
ui_print "  YAAP update it re-patches by itself, or, if something no longer fits,"
ui_print "  mounts nothing and shows a notification."
ui_print "- Then pick LHDC in Settings > Developer options > Bluetooth audio codec"
ui_print "  (it is the default for LHDC headphones)."
ui_print "  If the phone doesn't finish booting, the module turns itself off"
ui_print "  and reboots after ~5 min. Rescue: press Volume Down 3 times during"
ui_print "  boot (KernelSU safe mode: disables ALL modules)."
