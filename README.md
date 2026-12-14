# LHDC v5 for YAAP (OnePlus 12)

Android 17 contains an LHDC v5 Bluetooth encoder, but YAAP builds it switched off. This KernelSU module turns it on
and adds the audio output Android needs to play through it. Your other codecs (SBC, AAC, aptX, LDAC) keep using
the phone's DSP exactly as before. LHDC is encoded on the CPU, as on Pixels and on OxygenOS itself.

- **Follows YAAP updates by itself.** At every boot it looks at the ROM's own Bluetooth library and audio policy,
  and patches them only if they look exactly as expected. If an update changed them so they no longer match, it
  changes nothing and shows a notification. If YAAP ever turns LHDC on itself, the module only adds the audio output.
- **Includes one OxygenOS file.** YAAP lacks the Qualcomm audio driver that plays software-encoded Bluetooth audio,
  so the module brings OxygenOS's (`audio.bluetooth_qti.default.so`). It is used only while YAAP's Qualcomm
  Bluetooth audio libraries are exactly the ones it was built for.
- **Nothing is written to the system.** Three files are bind-mounted at boot. Disable or remove the module and
  reboot, and the stock files are back.

Tested on YAAP 17-Calypso-waffle-20261208 (`CP2A.260605.016`) with KernelSU-Next and OnePlus Buds Pro 3 (LHDC v5, 48 kHz / 24 bit).
How it works: [docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md). Building it yourself: [docs/BUILDING.md](docs/BUILDING.md).
Releases contain the ready zip.

## Install
1. KernelSU-Next app → Modules → Install → `yaap_lhdc-v1.0.zip` (from Releases, or `out/` after a build).
   The installer runs the same checks and refuses if your ROM doesn't fit.
2. Reboot.
3. The module's description should read "Active: LHDC v5 switched on …". Details:
   `adb shell su -c cat /data/adb/modules/yaap_lhdc/log.txt`.
4. Connect LHDC headphones. It becomes their default codec. Settings → Developer options → Bluetooth audio codec
   shows LHDC, and its quality settings.

## Remove
KernelSU-Next app → Modules → yaap_lhdc → Remove (or the switch, to disable it), then reboot.
From a PC: `adb shell su -c 'touch /data/adb/modules/yaap_lhdc/remove'`, then reboot.
Removing also deletes `/data/adb/yaap_lhdc`, where the module keeps its patched copies (about 16 MB).

## If something goes wrong
- **LHDC connects but there is no sound, or Bluetooth misbehaves:** pick another codec in Developer options, or
  disable the module (`adb shell su -c 'touch /data/adb/modules/yaap_lhdc/disable'`) and reboot.
- **No sound at all after a boot:** the module checks for this. If the audio system rejected the changed policy, it
  removes it, restarts audio, disables itself and tells you in a notification.
- **The phone does not finish booting:** the module turns itself off and reboots by itself after about 5 minutes.
  If you don't want to wait, force a reboot (hold Power + Volume Up for about 10 s). At the next boot the module
  sees that the last boot did not finish and mounts nothing.
- **Still stuck: KernelSU safe mode.** While the phone boots, press Volume Down 3 times or more. KernelSU boots without
  modules and marks **all** of them disabled. Remove this one in the app, re-enable the others, and reboot.
