#!/system/bin/sh
# After boot: boot-loop guard (second half, same as the camera and hwui modules), health checks, notification.
# - Not active this boot (post-mount.sh refused): notify the reason once (e.g. after a YAAP update).
# - Active: clear boot_pending once Android has booted and system_server is stable; if Android never finishes
#   booting, disable the module and reboot. Then check that audioserver loaded the policy (if its primary module is
#   missing, audio is broken: unmount, restart audioserver on the stock policy, disable, notify) and that the
#   Bluetooth app runs our stack.
MODDIR=${0%/*}
. $MODDIR/common.sh
st=$(cat $STATE 2>/dev/null)
[ -n "$st" ] || exit 0          # module was disabled: post-mount.sh did not run

# Explicit return 0: a while loop whose body ran returns the status of the body's last command (here the failed
# timeout test), which made a completed boot look like a timeout (v1.0 first install, 2026-12-13).
wait_boot() {
    t=0
    while [ "$(getprop $BOOT_PROP)" != 1 ]; do
        sleep 5; t=$((t+5)); [ $t -ge ${1:-300} ] && return 1
    done
    return 0
}

case "$st" in
    inactive\|*)
        wait_boot 600 || exit 0
        sleep 15
        notify "LHDC is off: ${st#inactive|}. Nothing was changed. Details: /data/adb/modules/yaap_lhdc/log.txt"
        exit 0 ;;
esac
IFS="|" read -r _ LIB_MODE APC_TARGET LIB_PAYLOAD <<EOF
$st
EOF

if ! wait_boot $BOOT_WAIT; then
    log E "boot did not complete in $BOOT_WAIT s -> disabling module and rebooting"
    touch $MODDIR/disable; rm -f $PENDING
    set_desc "DISABLED: Android did not finish booting with the module, it rebooted without it (log: $LOG)."
    [ "$LHDC_TEST" = 1 ] && { echo "REBOOT (test: not done)"; exit 0; }
    sync; sleep 1; reboot
    exit 0
fi
log I "boot completed"

# system_server must keep the same pid for 20 s in a row; give it up to 10 min
t=0; ss=$(pidof system_server)
while [ $t -lt 600 ]; do
    sleep 20; t=$((t+20)); now=$(pidof system_server)
    [ -n "$now" ] && [ "$now" = "$ss" ] && break
    log W "system_server restarted ($ss -> $now)"; ss=$now
done
if [ $t -ge 600 ]; then
    log E "system_server kept restarting; the module will stay off on the next boot"; exit 0
fi
rm -f $PENDING
log I "system stable, boot guard cleared"

# audioserver
# Act only on a real dump (module list present) without the primary module; no answer -> just log.
n=0
while :; do
    ap=$(dumpsys media.audio_policy 2>/dev/null)
    echo "$ap" | grep -q 'Handle: [0-9]*; "' && break
    n=$((n+1)); [ $n -ge 12 ] && break; sleep 5
done
if ! echo "$ap" | grep -q 'Handle: [0-9]*; "'; then
    log W "audioserver did not answer dumpsys for 60 s; audio checks skipped"
elif ! echo "$ap" | grep -q 'Handle: [0-9]*; "primary"'; then
    log E "audioserver has no primary module: the policy did not load -> unmounting, restarting audioserver, disabling"
    for f in $APC_TARGET $HAL_TARGET $LIB_TARGET; do mounted_over $f && $NS $TB/umount -l $f; done
    killall audioserver 2>/dev/null
    touch $MODDIR/disable
    set_desc "DISABLED: audioserver could not use the changed audio policy; it was removed and the module disabled (log: $LOG)."
    notify "LHDC module disabled itself: the audio system did not accept the changed audio policy. Sound is back to stock. Details: /data/adb/modules/yaap_lhdc/log.txt"
    exit 0
fi
warn=
if echo "$ap" | grep -q 'Handle: [0-9]*; "bluetooth"'; then
    log I "audioserver loaded the software A2DP (\"bluetooth\") module"
else
    log W "audioserver has no \"bluetooth\" module: LHDC would connect but play nothing"
    warn="the audio system did not load the LHDC output"
fi

# Bluetooth app (only runs while Bluetooth is on): must map our copy of the stack
# (apps are forked from zygote, so zygote's mount namespace must show it too, even while Bluetooth is off)
if [ "$LIB_MODE" = patched ]; then
    pi=$($TB/stat -c %i "$LIB_PAYLOAD" 2>/dev/null)
    z=$($TB/pidof zygote64)
    if [ -n "$NS" ] && [ -n "$z" ]; then
        zi=$($TB/nsenter -t $z -m -- $TB/stat -c %i $LIB_TARGET 2>/dev/null)
        if [ "$zi" = "$pi" ]; then
            log I "zygote64 ($z) sees the patched stack at $LIB_TARGET"
        else
            log W "zygote64 ($z) sees inode '$zi' at $LIB_TARGET, ours is '$pi': apps get the stock stack (another module unmounted ours?)"
            warn="${warn:+$warn; }apps do not see the patched Bluetooth stack"
        fi
    fi
    bt=$(pidof com.android.bluetooth)
    if [ -n "$bt" ]; then
        bi=$(awk '$6 ~ /\/libbluetooth_jni\.so$/ { print $5; exit }' /proc/$bt/maps 2>/dev/null)
        if [ -n "$bi" ] && [ "$bi" = "$pi" ]; then
            log I "com.android.bluetooth ($bt) maps the patched stack (inode $bi)"
        else
            log W "com.android.bluetooth ($bt) maps libbluetooth_jni inode '$bi', ours is '$pi': stock stack, no LHDC"
            warn="${warn:+$warn; }Bluetooth runs the stock stack"
        fi
    else
        log I "Bluetooth is off; its stack is checked when it starts (logcat: 'initialized Source codec LHDCv5')"
    fi
fi

if [ -n "$warn" ]; then
    set_desc "Mounted, but: $warn (log: $LOG)."
    notify "LHDC module is mounted but $warn. Details: /data/adb/modules/yaap_lhdc/log.txt"
else
    rm -f $NOTICE     # working: a later problem is notified again
fi
exit 0
