#!/system/bin/sh
# KernelSU runs this after every module's post-fs-data.sh and after module mounting, and before zygote and
# audioserver start (apexd has activated the APEXes by then). From the ROM's current files it prepares
# (/data/adb/yaap_lhdc/cache, reused while the ROM's files don't change) and bind-mounts, in init's namespace:
#   - the Bluetooth stack with the LHDC v5 switch-off removed, over /apex/com.android.bt/lib64/libbluetooth_jni.so
#     (skipped if the ROM has no switch-off: LHDC built in);
#   - the audio policy with the software A2DP output for LHDC, over the policy file audioserver will load;
#   - OxygenOS's audio.bluetooth_qti HAL (reads Qualcomm's Bluetooth audio session) over audio.bluetooth.default.so.
# Anything unexpected -> nothing mounted, reason in the description, log.txt and (after boot) a notification.
# Nothing persists: a boot without this script (module disabled or removed) is the stock ROM.
#
#   post-mount.sh --check     only prepare and check (no mounts, no boot guard); prints OK or the reason
MODDIR=${0%/*}
. $MODDIR/common.sh

# returns 0 with LIB_*, APC_* and HAL_* set, or 1 with REASON
prepare() {
    [ -x $BIN ] || { REASON="patcher missing in the module"; return 1; }
    [ -f $FRAG ] || { REASON="audio policy fragment missing in the module"; return 1; }
    [ -f $LIB_TARGET ] || { REASON="$LIB_TARGET missing"; return 1; }
    mounted_over $LIB_TARGET && { REASON="something is already mounted over $LIB_TARGET"; return 1; }
    APC_TARGET=$(find_policy) || { REASON="no audio policy file found"; return 1; }
    mounted_over $APC_TARGET && { REASON="something is already mounted over $APC_TARGET"; return 1; }
    mounted_over $HAL_TARGET && { REASON="something is already mounted over $HAL_TARGET"; return 1; }
    prep_lib $LIB_TARGET || return 1
    prep_apc $APC_TARGET || return 1
    prep_hal || return 1
    if [ $LIB_MODE = patched ]; then clean_cache $LIB_PAYLOAD $APC_PAYLOAD $HAL_PAYLOAD; else clean_cache $APC_PAYLOAD $HAL_PAYLOAD; fi
    return 0
}

if [ "$1" = --check ]; then
    prepare || { echo "REJECT: $REASON"; exit 1; }
    echo "OK: stack $LIB_MODE${LIB_INFO:+ ($LIB_INFO)}; audio policy $APC_TARGET -> $APC_PAYLOAD; audio HAL $HAL_TARGET -> $HAL_PAYLOAD"; exit 0
fi

trim_log
rm -f $STATE
log I "---- boot: $(getprop ro.build.fingerprint)"

inactive() {
    log W "not mounted: $1"
    echo "inactive|$1" > $STATE
    set_desc "Inactive: $1. Nothing was mounted (log: $LOG)."
    exit 0
}

# Boot-loop guard: service.sh removes boot_pending once Android has booted and is stable. Still here means
# the last boot with our mounts never got there (it may have been another module, but stay off to be safe).
if [ -f $PENDING ]; then
    rm -f $PENDING; touch $MODDIR/disable
    log E "previous boot with the module did not complete -> module disabled, nothing mounted"
    echo "inactive|the previous boot with the module did not complete; the module disabled itself" > $STATE
    set_desc "DISABLED: the previous boot with the module did not complete, so nothing was mounted. Re-enable to try again (log: $LOG)."
    exit 0
fi

if [ $ZYGOTE_CHECK = 1 ] && $TB/pidof zygote64 zygote audioserver >/dev/null 2>&1; then
    inactive "zygote or audioserver was already running (boot scripts ran late); not mounting halfway"
fi

prepare || inactive "$REASON"
if [ $LIB_MODE = patched ]; then
    fix_attrs $LIB_PAYLOAD $LIB_TARGET u:object_r:system_lib_file:s0 || inactive "could not set owner, mode and label on the stack copy"
fi
fix_attrs $APC_PAYLOAD $APC_TARGET u:object_r:vendor_configs_file:s0 || inactive "could not set owner, mode and label on the policy copy"
fix_attrs $HAL_PAYLOAD $HAL_TARGET u:object_r:vendor_file:s0 || inactive "could not set owner, mode and label on the audio HAL copy"

undo() { for t in $LIB_TARGET $APC_TARGET $HAL_TARGET; do mounted_over $t && $NS $TB/umount -l $t; done; rm -f $PENDING; }

# bind_one <payload> <target> <expected sha256>: mount, make read-only, read back through the path.
bind_one() {
    err=$($NS $TB/mount -o bind $1 $2 2>&1) || { REASON="bind mount on $2 failed: $err"; return 1; }
    # read-only on top (toybox's remount says "busy" for a file bind; busybox does it). Not essential.
    [ -n "$BBX" ] && $NS $BBX mount -o remount,bind,ro $2 2>/dev/null || log W "read-only remount of $2 failed (stays read-write)"
    seen=$($NS $TB/sha256sum $2 2>/dev/null | cut -d' ' -f1)
    seenl=$($NS $TB/stat -c %C $2 2>/dev/null)
    [ "$seen" = "$3" ] && [ "$seenl" = "$(label $1)" ] || { REASON="after mounting, $2 reads as $seen ($seenl)"; return 1; }
    log I "mounted: $2 = $1 ($3, $seenl)"
}

touch $PENDING; sync
if [ $LIB_MODE = patched ]; then
    bind_one $LIB_PAYLOAD $LIB_TARGET $LIB_PATCHED_SHA256 || { undo; inactive "$REASON; unmounted again"; }
fi
bind_one $APC_PAYLOAD $APC_TARGET $APC_PATCHED_SHA256 || { undo; inactive "$REASON; unmounted again"; }
bind_one $HAL_PAYLOAD $HAL_TARGET $HAL_BLOB_SHA256 || { undo; inactive "$REASON; unmounted again"; }

echo "active|$LIB_MODE|$APC_TARGET|$LIB_PAYLOAD" > $STATE
if [ $LIB_MODE = patched ]; then
    set_desc "Active: LHDC v5 switched on in the Bluetooth stack + software A2DP output for it (checked at boot)."
else
    set_desc "Active: this ROM already builds LHDC v5 in; the module adds only its software A2DP output."
fi
exit 0
