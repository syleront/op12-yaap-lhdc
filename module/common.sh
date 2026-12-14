# Shared by the module scripts. The caller sets MODDIR.
# Nothing is mounted by the root manager (no system/ dir, plus skip_mount). post-mount.sh prepares and bind-mounts
# three files itself, from the ROM's own current files (so it follows YAAP updates):
#   1. LIB: the Bluetooth stack (com.android.bt APEX) with the LHDC v5 switch-off removed: bin/lhdcpatch finds the
#      one instruction by its exact shape and patches a copy ($CACHE), or refuses if the code looks different;
#   2. APC: the audio policy with an extra "bluetooth" module (software A2DP) that takes only AUDIO_FORMAT_LHDC
#      (bluetooth_module.xml inserted after the primary module);
#   3. HAL: the audio HAL library that module loads (/vendor/lib64/hw/audio.bluetooth.default.so) replaced by
#      OxygenOS's audio.bluetooth_qti.default.so (blobs/). YAAP's audio HAL registers Qualcomm's Bluetooth audio
#      provider (android.hardware.bluetooth.audio-impl-qti, needed for the DSP offload path) last, so the stack's
#      software A2DP session lives in Qualcomm's session library; AOSP's audio.bluetooth.default reads AOSP's and
#      never sees it ("session is not ready"). The OxygenOS blob is built against exactly YAAP's Qualcomm libs
#      (same sha256), so it is mounted only while those match. YAAP's stock policy has no "bluetooth" module, so
#      nothing else loads audio.bluetooth.default.so.
# If the ROM already builds LHDC in (no switch-off in the stack), LIB is skipped. Otherwise all or nothing.

LIB_TARGET=/apex/com.android.bt/lib64/libbluetooth_jni.so
BIN=$MODDIR/bin/lhdcpatch
FRAG=$MODDIR/bluetooth_module.xml
HAL_TARGET=/vendor/lib64/hw/audio.bluetooth.default.so
HAL_BLOB=$MODDIR/blobs/audio.bluetooth_qti.default.so   # OxygenOS 16 CPH2581_11.F.54 /vendor/lib64/hw
HAL_BLOB_SHA256=db699f09cb8364304859bc7cbc86a17d5fc9bf0b97d4317dcfab4276c01a920b
VENDOR_LIB=/vendor/lib64
# The Qualcomm libraries the blob runs against (paths under VENDOR_LIB, sha256 as on OxygenOS 16 and YAAP
# CP2A.260605.016). Any difference -> the HAL is not replaced and nothing is mounted.
HAL_DEPS="libbluetooth_audio_session_aidl_qti.so=1b9631c4a9f2724d43871be328293ad3607ad1ce0890412802a4d20ec4a366cb
hw/android.hardware.bluetooth.audio-impl-qti.so=7fe0d96b0078059327a6e35e3712aebc6c66ff388e57796607c96e9359ce8408
libbluetooth_audio_session_qti.so=ac74918f36c1a48bccca8cc6600876779663ef3ca090f630a35e166f2d099e9c
libbluetooth_audio_session_qti_2_1.so=832b77bb6b58bd99c1bb2296be094abdf3a95084b5818a92e2f8dc2b44a9c875
android.hardware.bluetooth.audio-V3-ndk.so=any"
# The copies live outside /data/adb/modules: NeoZygisk (and similar) give zygote a "clean" mount namespace by
# unmounting every mount whose source is under /data/adb/modules. libhwui survives that only because zygote has
# preloaded it by then; the Bluetooth app loads libbluetooth_jni.so later and got the stock file (2026-12-13).
# Mounts from other /data/adb dirs (as the camera module's /data/adb/opcamera) are kept. uninstall.sh deletes it.
DATADIR=/data/adb/yaap_lhdc
CACHE=$DATADIR/cache
LOG=$MODDIR/log.txt
PENDING=$MODDIR/boot_pending             # boot-loop guard: set before mounting, cleared by service.sh
NOTICE=$MODDIR/last_notice               # last notification text, so the same problem is not re-posted each boot
TB=/system/bin                           # toybox tools by full path (ksud runs us in busybox ash)
NS="$TB/nsenter -t 1 -m --"              # mount in init's namespace, as zygote and audioserver will see it
MI=/proc/1/mountinfo
RUN=/dev                                 # tmpfs: state is gone after a reboot
ZYGOTE_CHECK=1
BOOT_PROP=sys.boot_completed             # service.sh waits for this to be 1 ...
BOOT_WAIT=300                            # ... this many seconds, then disables the module and reboots
BBX=                                     # the root manager's busybox, only for the read-only remount
for b in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    [ -x $b ] && { BBX=$b; break; }
done

# Test mode (only from a copy outside /data/adb/modules, in a throwaway mount namespace, see AGENTS.md):
# mount in our own namespace, keep the state next to the scripts, ignore the running zygote.
# LHDC_TEST_LIB / LHDC_TEST_APC: use these files as the ROM's stack / audio policy (with --check).
TEST_APC=
if [ "$LHDC_TEST" = 1 ]; then
    case "$MODDIR" in /data/adb/modules*) echo "LHDC_TEST refused inside /data/adb/modules"; exit 1 ;; esac
    NS=""; MI=/proc/self/mountinfo; RUN=$MODDIR; ZYGOTE_CHECK=0; DATADIR=$MODDIR; CACHE=$MODDIR/cache
    LIB_TARGET=${LHDC_TEST_LIB:-$LIB_TARGET}; TEST_APC=$LHDC_TEST_APC
    VENDOR_LIB=${LHDC_TEST_VENDOR_LIB:-$VENDOR_LIB}  # a copy of the Qualcomm libs, to test the mismatch case
    BOOT_PROP=${LHDC_TEST_BOOT_PROP:-$BOOT_PROP}   # a debug.* prop the test flips to 1 later
    BOOT_WAIT=${LHDC_TEST_BOOT_WAIT:-$BOOT_WAIT}
fi
STATE=$RUN/yaap_lhdc.state               # written by post-mount.sh, read by service.sh

log() { echo "$(date '+%m-%d %H:%M:%S') [$1] $2" >> $LOG; }
trim_log() { [ -f $LOG ] && [ $(wc -l < $LOG) -gt 300 ] && { tail -n 150 $LOG > $LOG.tmp; mv $LOG.tmp $LOG; }; }

# Replace the description line (awk + ENVIRON: the text is free-form, never parsed as a pattern).
set_desc() {
    p=$MODDIR/module.prop
    grep -q '^id=' $p || return 1
    DESC="$1" awk '/^description=/ { print "description=" ENVIRON["DESC"]; done = 1; next } { print }
        END { if (!done) print "description=" ENVIRON["DESC"] }' $p > $p.tmp &&
        grep -q '^id=' $p.tmp && cat $p.tmp > $p
    rm -f $p.tmp
}

# Notification in the shade (as the shell user: posting as root is silently dropped). Same text as last time ->
# not posted again.
notify() {
    [ "$(cat $NOTICE 2>/dev/null)" = "$1" ] && return 0
    echo "$1" > $NOTICE
    [ "$LHDC_TEST" = 1 ] && { echo "NOTIFY: $1"; return 0; }
    su 2000 -c "cmd notification post -S bigtext -t 'LHDC module (yaap_lhdc)' yaap_lhdc '$(echo "$1" | tr -d "'")'" \
        >/dev/null 2>&1 || log W "could not post the notification"
}

sha() { $TB/sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
label() { $TB/stat -c %C "$1" 2>/dev/null; }
mounted_over() { awk -v t="$1" '$5 == t { f = 1 } END { exit !f }' $MI; }
ptrue() { case "$(getprop $1)" in 1|true|y|yes|on) return 0 ;; esac; return 1; }

# The audio policy file audioserver loads (AOSP 17 system/media audio_config.h,
# audio_get_audio_policy_config_file + audio_get_configuration_paths).
find_policy() {
    [ -n "$TEST_APC" ] && { echo $TEST_APC; return 0; }
    sku=$(getprop ro.boot.product.vendor.sku)
    if [ -n "$sku" ]; then dirs="/odm/etc /vendor/etc/audio/sku_$sku /vendor/etc /system/etc"
    else dirs="/odm/etc /vendor/etc /system/etc"; fi
    alt=
    if ptrue ro.bluetooth.a2dp_offload.supported; then
        if ptrue persist.bluetooth.bluetooth_audio_hal.disabled && ptrue persist.bluetooth.a2dp_offload.disabled; then
            alt=audio_policy_configuration_bluetooth_legacy_hal.xml
        elif ptrue persist.bluetooth.a2dp_offload.disabled; then
            alt=audio_policy_configuration_a2dp_offload_disabled.xml
        elif ! ptrue ro.bluetooth.leaudio_offload.supported || ptrue persist.bluetooth.leaudio_offload.disabled; then
            alt=audio_policy_configuration_le_offload_disabled.xml
        fi
    elif ptrue persist.bluetooth.bluetooth_audio_hal.disabled; then alt=audio_policy_configuration_bluetooth_legacy_hal.xml
    else alt=audio_policy_configuration_a2dp_offload_disabled.xml; fi
    for n in $alt audio_policy_configuration.xml; do
        for d in $dirs; do [ -r $d/$n ] && { echo $d/$n; return 0; }; done
    done
    return 1
}

# prep_lib <stock lib>: sets LIB_MODE (patched | builtin) and LIB_PAYLOAD, LIB_PATCHED_SHA256, LIB_INFO.
# Sets REASON and fails if the stack can't be handled.
prep_lib() {
    s=$(sha "$1"); [ -n "$s" ] || { REASON="cannot read $1"; return 1; }
    LIB_PAYLOAD=$CACHE/bt-$s.so
    if [ -f $LIB_PAYLOAD ] && [ -f $LIB_PAYLOAD.info ] && . $LIB_PAYLOAD.info && [ "$(sha $LIB_PAYLOAD)" = "$LIB_PATCHED_SHA256" ]; then
        LIB_MODE=patched; return 0
    fi
    rm -f $LIB_PAYLOAD $LIB_PAYLOAD.info
    mkdir -p $CACHE
    out=$($BIN patch "$1" $LIB_PAYLOAD 2>&1); rc=$?
    case $rc in
        0)  LIB_PATCHED_SHA256=$(sha $LIB_PAYLOAD); LIB_INFO=$out
            printf 'LIB_PATCHED_SHA256=%s\nLIB_INFO="%s"\n' "$LIB_PATCHED_SHA256" "$out" > $LIB_PAYLOAD.info
            log I "patched a copy of the Bluetooth stack ($s): $out"
            LIB_MODE=patched; return 0 ;;
        2)  rm -f $LIB_PAYLOAD; LIB_MODE=builtin
            log I "Bluetooth stack ($s) has no LHDC switch-off (built in as enabled?): only the audio output is needed"
            return 0 ;;
        3)  rm -f $LIB_PAYLOAD; REASON="the Bluetooth stack changed (YAAP update?) and the LHDC switch-off was not found in the expected form ($out)"; return 1 ;;
        *)  rm -f $LIB_PAYLOAD; REASON="patcher failed: $out"; return 1 ;;
    esac
}

# prep_apc <stock policy>: sets APC_PAYLOAD, APC_PATCHED_SHA256. Sets REASON and fails otherwise.
prep_apc() {
    s=$(sha "$1"); [ -n "$s" ] || { REASON="cannot read $1"; return 1; }
    APC_PAYLOAD=$CACHE/apc-$s.xml
    grep -q 'yaap-lhdc' "$1" && { REASON="$1 already contains the LHDC output"; return 1; }
    grep -q '<module name="bluetooth"' "$1" && { REASON="$1 already has a bluetooth module (ROM changed?)"; return 1; }
    [ $(grep -c '<module name="primary"' "$1") = 1 ] || { REASON="$1: primary module not found exactly once"; return 1; }
    grep -q 'encodedFormats=' "$1" || { REASON="$1: A2DP ports without encodedFormats, unexpected layout"; return 1; }
    mkdir -p $CACHE
    awk -v frag="$FRAG" '
        /<module name="primary"/ { inprim = 1 }
        { print }
        inprim && /^[[:space:]]*<\/module>[[:space:]]*$/ {
            while ((getline l < frag) > 0) print l
            inprim = 0; done++
        }
        END { if (done != 1) exit 1 }' "$1" > $APC_PAYLOAD.tmp || { rm -f $APC_PAYLOAD.tmp; REASON="$1: end of the primary module not found"; return 1; }
    # the result must be the stock file plus exactly the fragment
    a=$(wc -l < "$1"); f=$(wc -l < $FRAG); o=$(wc -l < $APC_PAYLOAD.tmp)
    [ $o = $((a + f)) ] && [ $(grep -c '<module name="bluetooth"' $APC_PAYLOAD.tmp) = 1 ] ||
        { rm -f $APC_PAYLOAD.tmp; REASON="generated policy looks wrong ($a + $f != $o lines)"; return 1; }
    mv $APC_PAYLOAD.tmp $APC_PAYLOAD
    APC_PATCHED_SHA256=$(sha $APC_PAYLOAD)
}

# prep_hal: sets HAL_PAYLOAD (a copy of the blob in $CACHE: the mount source must not be under /data/adb/modules).
# Sets REASON and fails if the blob or the Qualcomm libraries it needs are not exactly as expected.
prep_hal() {
    [ -f $HAL_TARGET ] || { REASON="$HAL_TARGET missing"; return 1; }
    [ "$(sha $HAL_BLOB)" = $HAL_BLOB_SHA256 ] || { REASON="the module's audio HAL blob is damaged"; return 1; }
    for d in $HAL_DEPS; do
        f=$VENDOR_LIB/${d%%=*}; want=${d#*=}
        [ -f $f ] || { REASON="the vendor Bluetooth audio library $f is missing"; return 1; }
        [ $want = any ] || [ "$(sha $f)" = $want ] ||
            { REASON="the vendor Bluetooth audio library $f changed (YAAP update?), the OxygenOS audio HAL may not fit it"; return 1; }
    done
    HAL_PAYLOAD=$CACHE/bthal-$HAL_BLOB_SHA256.so
    [ "$(sha $HAL_PAYLOAD)" = $HAL_BLOB_SHA256 ] && return 0
    mkdir -p $CACHE; cp $HAL_BLOB $HAL_PAYLOAD.tmp && mv $HAL_PAYLOAD.tmp $HAL_PAYLOAD
    [ "$(sha $HAL_PAYLOAD)" = $HAL_BLOB_SHA256 ] || { rm -f $HAL_PAYLOAD; REASON="could not copy the audio HAL blob"; return 1; }
}

# Owner, mode and SELinux label of the stock file ($2) on our copy ($1); $3 = label if $2 has none.
fix_attrs() {
    lbl=$(label $2); [ -n "$lbl" ] || lbl=$3
    $TB/chown 0:0 $1 && $TB/chmod 0644 $1 && $TB/chcon "$lbl" $1 || return 1
    [ "$(label $1)" = "$lbl" ] && [ "$($TB/stat -c %u:%g:%a $1)" = "0:0:644" ]
}

# Keep only the cache files named in $@.
clean_cache() {
    for f in $CACHE/*; do
        [ -e "$f" ] || continue
        keep=0; for k in "$@"; do case "$f" in "$k"|"$k".info) keep=1 ;; esac; done
        [ $keep = 1 ] || rm -f "$f"
    done
}
