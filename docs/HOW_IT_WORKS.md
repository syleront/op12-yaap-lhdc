# How it works

## Why YAAP has no LHDC
- AOSP 17 (`packages/modules/Bluetooth`, `android-17.0.0_r1`) contains Savitech's LHDC v5 encoder (Rust,
  `system/audio/codecs/lhdcv5`, `system/stack/a2dp/a2dp_vendor_lhdcv5*.cc`). YAAP's `com.android.bt` APEX is built
  with all of it, and the framework side is ready too. `A2dpCodecConfig` gives LHDC v5 priority 5002 (above LDAC),
  and `AudioSystem` maps it to `AUDIO_FORMAT_LHDC`.
- The only gate is the read-only aconfig flag `com.android.bluetooth.flags.lhdc_codec_support`. YAAP builds
  it disabled (vendor_yaap: "Disable lhdc - doesnt work and breaks bt if sw support"). If the flag is
  off, `A2dpCodecs::init()` (`a2dp_codec_config.cc`) gives codec index 7 (LHDC v5) priority DISABLED.
- Switching the flag on is not enough, for two more reasons below. The audio policy has no output for
  `AUDIO_FORMAT_LHDC`, and the HAL that would play software-encoded A2DP can't see the Bluetooth stack's session.
- OxygenOS encodes LHDC on the CPU as well. Its DSP firmware has no LHDC encoder. LHDC uses Savitech's libraries
  in `/system/lib64` and Qualcomm's software Bluetooth audio HAL `audio.bluetooth_qti.default.so`. So software
  encoding on YAAP is the same approach as stock.

## What the module changes
Three bind mounts, made by `post-mount.sh` in init's mount namespace before zygote and audioserver start.
Nothing is written to any partition.

### 1. The Bluetooth stack: `/apex/com.android.bt/lib64/libbluetooth_jni.so`
`bin/lhdcpatch` (`src/lhdcpatch.c`) writes a copy with one instruction changed. The flag getter is a shared
`mov w0, wzr; ret` stub (identical code folding), so the call site is patched rather than the getter.

The patcher accepts only this exact shape, exactly once:
1. The string "LHDCv5 codec disabled" appears once, in a data section.
2. An `adrp` + `add` pair references it.
3. Within the 48 instructions before that reference: `cmp wN, #7` → `b.ne T` → `tbnz w0, #0, T`, with the same
   forward target T past the reference.

Then `tbnz` becomes `b T`. The patcher re-reads the copy and checks that only those 4 bytes differ.

Exit codes:
- 2: the string is absent. The flag is built in as enabled, so the stack is left alone.
- 3: no unique site. The code is unknown, so nothing is mounted.

YAAP `CP2A.260605.016`: stock sha256 `8690e2e0…ea3677`, site 0x7c0ee0, `60 05 00 37` → `2b 00 00 14`.

### 2. The audio policy audioserver loads
Found with the same rules as AOSP's `audio_config.h`. On the OnePlus 12 that is
`/vendor/etc/audio/sku_pineapple/audio_policy_configuration.xml`.

`bluetooth_module.xml` is inserted after the primary module: a `bluetooth` module with one dynamic mixPort and the
three A2DP device ports, with `encodedFormats="AUDIO_FORMAT_LHDC"` only.
- Why it's needed: AudioService passes the codec's format to the audio policy, with no SBC fallback. Policy
  matches only device ports whose `encodedFormats` contain that format. The primary (DSP offload) module lists
  SBC, AAC, aptX (HD/adaptive), LDAC, CELT and TWS+, but not LHDC.
- Why LHDC only: modules are searched in file order, so SBC, AAC, aptX and LDAC still go to the primary module.
  DSP offload for them is unchanged.

The result must be exactly the stock file plus the fragment, or nothing is mounted.

### 3. The software A2DP HAL: `/vendor/lib64/hw/audio.bluetooth.default.so`
This is the library the `bluetooth` module loads. It's replaced by OxygenOS's `audio.bluetooth_qti.default.so`.

Why: the audio HAL service registers two Bluetooth audio providers under the same name,
`android.hardware.bluetooth.audio.IBluetoothAudioProviderFactory/default`.
1. AOSP's `android.hardware.bluetooth.audio-impl.so` registers first.
2. About 50 ms later, Qualcomm's `android.hardware.bluetooth.audio-impl-qti.so` replaces it. The primary HAL's DSP
   offload path creates this one through `btaudio_offload_if.so`.

The Bluetooth stack starts later, so it always gets Qualcomm's provider. That provider keeps sessions in
`libbluetooth_audio_session_aidl_qti.so`, but AOSP's `audio.bluetooth.default` reads
`libbluetooth_audio_session_aidl.so`. The result:
- `A2DP_SOFTWARE_ENCODING_DATAPATH is not ready` and `cannot init HAL` in the logs;
- `APM failed to make available A2DP device`;
- LHDC connects, but nothing plays.

OxygenOS's `audio.bluetooth_qti` reads Qualcomm's session library. YAAP doesn't ship it, but every Qualcomm
Bluetooth audio library it depends on is byte-identical between OxygenOS 16 and YAAP. The module mounts it only
while these still match (`HAL_DEPS` in `common.sh`):

| library | sha256 |
|---|---|
| `libbluetooth_audio_session_aidl_qti.so` | `1b9631c4…` |
| `hw/android.hardware.bluetooth.audio-impl-qti.so` | `7fe0d96b…` |
| `libbluetooth_audio_session_qti.so` | `ac74918f…` |
| `libbluetooth_audio_session_qti_2_1.so` | `832b77bb…` |

YAAP's stock policy has no `bluetooth` module, so nothing else loads that file.

## At every boot
`post-mount.sh` (KernelSU runs it after apexd has activated the APEXes, before zygote):
1. Checks the targets exist and nothing is mounted over them.
2. Prepares the three copies in `/data/adb/yaap_lhdc/cache` and reuses them while the ROM's files don't change.
3. Copies owner, mode and SELinux label from the stock files.
4. Mounts the copies and reads each one back (sha256 + label). If any check fails, it unmounts everything.

Anything unexpected means nothing is mounted. The reason goes to the module description, `log.txt` and, after boot,
a notification.

The copies live outside `/data/adb/modules` because some Zygisk implementations (e.g. NeoZygisk) give zygote a
"clean" mount namespace without mounts sourced from there. The Bluetooth app would then load the stock stack.

`service.sh`:
- Boot-loop guard: if Android doesn't finish booting within 5 minutes, it disables the module and reboots. A
  leftover `boot_pending` flag at the next boot also disables it.
- Health checks:
  - audioserver loaded the primary and bluetooth modules;
  - zygote and the Bluetooth app see the patched stack.
- If audioserver lost its primary module, it unmounts everything, restarts audio and disables the module.

## Notes
- The "HD audio" switch on a Bluetooth device's page is hidden for Google Fast Pair headphones (e.g. OnePlus Buds
  Pro 3). Google Play Services' Fast Pair device-settings config hides the Calls, Media audio and HD audio entries,
  and on Pixels they come back through the Pixel support app, which YAAP doesn't have. Use Developer options →
  Bluetooth audio codec instead.
- LHDC is encoded in the Bluetooth process: about 11 % of one CPU at 48 kHz/24-bit, 400 kbps (Buds Pro 3).
