# Building

## Requirements
- Android NDK (r29 tested) for the static arm64 `lhdcpatch`. `tools/build.sh` finds it under
  `%LOCALAPPDATA%\Android\Sdk\ndk`, or set `NDK=`.
- Git Bash on Windows, or Linux.
- The one proprietary file, OxygenOS's Qualcomm Bluetooth audio HAL, in `module/blobs/` (not in this repository).

## The blob
`module/blobs/audio.bluetooth_qti.default.so` comes from `/vendor/lib64/hw/` of the OnePlus 12 OxygenOS 16 OTA
`CPH2581_11.F.54` (`OxygenOS16_CPH2581_11.F.54_OTA_full.zip`). Its sha256 is
`db699f09cb8364304859bc7cbc86a17d5fc9bf0b97d4317dcfab4276c01a920b`.

```sh
tools/extract_blob.sh OxygenOS16_CPH2581_11.F.54_OTA_full.zip [path/to/payload-dumper-go]
```
It needs [payload-dumper-go](https://github.com/ssut/payload-dumper-go) and `fsck.erofs` (erofs-utils), so run it
in WSL on Windows. The build refuses a missing or different blob.

## Build
```sh
tools/build.sh                                   # → out/yaap_lhdc-<version>.zip
TEST_LIB=libbluetooth_jni.so tools/build.sh      # also runs a host build of lhdcpatch on that library
```

## Tests on the phone (root)
Both tests leave the phone's own state unchanged.

- `tools/device_nstest.sh` runs `post-mount.sh` in a throwaway mount namespace. It covers the stock files, the
  cache, a damaged cache, an unknown or already patched stack, LHDC built in, a broken policy, changed or missing
  Qualcomm libraries, a real run, and the boot guard.
- `tools/device_svctest.sh` runs `service.sh` in test mode. It covers notifications, the boot guard (a late boot,
  and a boot that never completes) and the stack checks.

Usage is in the header of each script.

## After a YAAP update
- **"The Bluetooth stack changed":** pull `/apex/com.android.bt/lib64/libbluetooth_jni.so` and look at the code
  around the "LHDCv5 codec disabled" reference. Adapt `src/lhdcpatch.c`, add the case to the tests, and rebuild.
- **"A vendor Bluetooth audio library changed":** compare the new Qualcomm libraries with the OxygenOS ones the
  blob was taken from, or take the blob from an OxygenOS build whose libraries match. Then update `HAL_DEPS` and
  the blob.
