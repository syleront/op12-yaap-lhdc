#!/system/bin/sh
# On-phone test of the module scripts in a throwaway mount namespace. Run as root:
#   adb push out/yaap_lhdc-<ver>.zip /data/local/tmp/lhdc_t.zip
#   adb push tools/device_nstest.sh /data/local/tmp/lhdc_nstest.sh
#   adb shell su -c sh /data/local/tmp/lhdc_nstest.sh
# Changes nothing outside the namespace (and /data/local/tmp/lhdc_t*, deleted at the end).
BB=/data/adb/ksu/bin/busybox
T=/data/local/tmp/lhdc_t
rm -rf $T; mkdir -p $T; cd $T && $BB unzip -q /data/local/tmp/lhdc_t.zip && chmod 755 $T/bin/lhdcpatch && cd /
before=$(grep -E "libbluetooth_jni|audio_policy_configuration|audio.bluetooth.default" /proc/self/mountinfo | wc -l)
$BB unshare -m --propagation private $BB sh -c '
T=/data/local/tmp/lhdc_t; BB=/data/adb/ksu/bin/busybox; export ASH_STANDALONE=1 LHDC_TEST=1
LIB=/apex/com.android.bt/lib64/libbluetooth_jni.so
APC=/vendor/etc/audio/sku_$(getprop ro.boot.product.vendor.sku)/audio_policy_configuration.xml
run() { echo "--- $1:"; shift; "$@"; echo "    exit $?"; }
grep -q " $APC " /proc/self/mountinfo && run "a mount already over the policy" $BB sh $T/post-mount.sh --check
while grep -q " $APC " /proc/self/mountinfo; do umount -l $APC; done
while grep -q " $LIB " /proc/self/mountinfo; do umount -l $LIB; done
HAL=/vendor/lib64/hw/audio.bluetooth.default.so
while grep -q " $HAL " /proc/self/mountinfo; do umount -l $HAL; done
run "stock (first: patches into cache)" $BB sh $T/post-mount.sh --check
ls -la $T/cache; sha256sum $T/cache/*.so $T/cache/*.xml
run "stock again (cache hit)" $BB sh $T/post-mount.sh --check
f=$(ls $T/cache/bt-*.so); printf "\x00" | dd of=$f bs=1 seek=4096 conv=notrunc 2>/dev/null
run "damaged cache (must re-patch)" $BB sh $T/post-mount.sh --check; sha256sum $f
o=$($T/bin/lhdcpatch find $LIB | sed "s/OFFSET=\([0-9]*\).*/\1/")
cp $LIB /data/local/tmp/lhdc_t_mut.so; printf "\xff\x1a\x00\x71" | dd of=/data/local/tmp/lhdc_t_mut.so bs=1 seek=$((o-8)) conv=notrunc 2>/dev/null
LHDC_TEST_LIB=/data/local/tmp/lhdc_t_mut.so run "unknown stack (cmp #6)" $BB sh $T/post-mount.sh --check
cp $T/cache/bt-*.so /data/local/tmp/lhdc_t_mut.so
LHDC_TEST_LIB=/data/local/tmp/lhdc_t_mut.so run "already patched stack" $BB sh $T/post-mount.sh --check
cp $LIB /data/local/tmp/lhdc_t_mut.so; sed -i "s/LHDCv5 codec disabled/LHDCv5 codec disab1ed/" /data/local/tmp/lhdc_t_mut.so
LHDC_TEST_LIB=/data/local/tmp/lhdc_t_mut.so run "no switch-off string (LHDC built in)" $BB sh $T/post-mount.sh --check
grep -v "module name=\"primary\"" $APC > /data/local/tmp/lhdc_t_bad.xml
LHDC_TEST_APC=/data/local/tmp/lhdc_t_bad.xml run "policy without primary module" $BB sh $T/post-mount.sh --check
V=/data/local/tmp/lhdc_t_vendor; mkdir -p $V/hw; for f in libbluetooth_audio_session_aidl_qti.so libbluetooth_audio_session_qti.so libbluetooth_audio_session_qti_2_1.so android.hardware.bluetooth.audio-V3-ndk.so hw/android.hardware.bluetooth.audio-impl-qti.so; do cp /vendor/lib64/$f $V/$f; done
LHDC_TEST_VENDOR_LIB=$V run "vendor libs as on the phone (copy)" $BB sh $T/post-mount.sh --check
printf Z | dd of=$V/libbluetooth_audio_session_aidl_qti.so bs=1 seek=4096 conv=notrunc 2>/dev/null
LHDC_TEST_VENDOR_LIB=$V run "Qualcomm session lib changed" $BB sh $T/post-mount.sh --check
cp /vendor/lib64/libbluetooth_audio_session_aidl_qti.so $V/; rm -f $V/hw/android.hardware.bluetooth.audio-impl-qti.so
LHDC_TEST_VENDOR_LIB=$V run "Qualcomm provider missing" $BB sh $T/post-mount.sh --check; rm -rf $V
rm -f /data/local/tmp/lhdc_t_mut.so /data/local/tmp/lhdc_t_bad.xml
run "real run" $BB sh $T/post-mount.sh
cat $T/log.txt; cat $T/yaap_lhdc.state; grep description $T/module.prop; ls $T/cache
sha256sum $LIB $APC $HAL; ls -Z $LIB $APC $HAL; grep -c "<module name=\"bluetooth\"" $APC
run "second run (boot_pending left)" $BB sh $T/post-mount.sh; grep description $T/module.prop; ls $T/disable
'
after=$(grep -E "libbluetooth_jni|audio_policy_configuration|audio.bluetooth.default" /proc/self/mountinfo | wc -l)
echo "--- original namespace: mounts on the targets before $before, after $after; stack $(sha256sum /apex/com.android.bt/lib64/libbluetooth_jni.so | cut -c1-16)"
rm -rf $T /data/local/tmp/lhdc_t.zip
