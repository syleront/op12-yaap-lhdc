#!/system/bin/sh
# On-phone test of service.sh in test mode (notifications are echoed). Needs /data/local/tmp/lhdc_t.zip and the
# live-test copy /data/local/tmp/lhdc/libbluetooth_jni.so mounted for com.android.bluetooth (see AGENTS.md). ~1 min.
BB=/data/adb/ksu/bin/busybox; T=/data/local/tmp/lhdc_t
rm -rf $T; mkdir -p $T; cd $T && $BB unzip -q /data/local/tmp/lhdc_t.zip && chmod 755 bin/lhdcpatch && cd /
export ASH_STANDALONE=1 LHDC_TEST=1
echo "=== inactive state"
echo "inactive|the Bluetooth stack changed (test)" > $T/yaap_lhdc.state
$BB sh $T/service.sh; echo "exit $?"; cat $T/last_notice
echo "=== same again (must not re-notify)"; $BB sh $T/service.sh
echo "=== active, our payload not the one Bluetooth maps"
rm -f $T/last_notice; mkdir -p $T/cache; cp /data/local/tmp/lhdc/libbluetooth_jni.so $T/cache/bt-x.so
echo "active|patched|/vendor/etc/audio/sku_pineapple/audio_policy_configuration.xml|$T/cache/bt-x.so" > $T/yaap_lhdc.state
touch $T/boot_pending; $BB sh $T/service.sh; echo "exit $?"; ls $T/boot_pending 2>&1; cat $T/log.txt; grep description $T/module.prop
echo "=== active, boot completes 8 s after start (the wait loop runs: must clear the guard, not disable)"
rm -f $T/last_notice $T/disable $T/log.txt; touch $T/boot_pending; setprop debug.yaap_lhdc.boot 0
( sleep 8; setprop debug.yaap_lhdc.boot 1 ) &
LHDC_TEST_BOOT_PROP=debug.yaap_lhdc.boot $BB sh $T/service.sh; echo "exit $?"
ls $T/boot_pending $T/disable 2>&1; head -3 $T/log.txt
echo "=== active, boot never completes (timeout 10 s: must disable, test mode skips the reboot)"
rm -f $T/disable $T/log.txt; touch $T/boot_pending; setprop debug.yaap_lhdc.boot 0
LHDC_TEST_BOOT_PROP=debug.yaap_lhdc.boot LHDC_TEST_BOOT_WAIT=10 $BB sh $T/service.sh; echo "exit $?"
ls $T/boot_pending $T/disable 2>&1; cat $T/log.txt; grep description $T/module.prop; setprop debug.yaap_lhdc.boot ""
rm -f $T/disable
echo "=== active, payload = the file Bluetooth maps (live test copy)"
rm -f $T/last_notice
echo "active|patched|/vendor/etc/audio/sku_pineapple/audio_policy_configuration.xml|/data/local/tmp/lhdc/libbluetooth_jni.so" > $T/yaap_lhdc.state
$BB sh $T/service.sh; echo "exit $?"; tail -3 $T/log.txt; ls $T/last_notice 2>&1
rm -rf $T /data/local/tmp/lhdc_t.zip /data/local/tmp/lhdc_svc.sh
