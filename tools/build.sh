#!/bin/bash
# Builds the module zip (Git Bash on Windows; also Linux). The only ROM file needed is OxygenOS's Bluetooth audio
# HAL in module/blobs/ (git-ignored; tools/extract_blob.sh gets it from the OxygenOS OTA). The rest the module
# patches from the phone's own files at boot with bin/lhdcpatch.
#
#   tools/build.sh                       compile lhdcpatch (NDK, static arm64), stage module/, zip
#   TEST_LIB=<libbluetooth_jni.so> tools/build.sh    also run the host build of lhdcpatch on that lib first
#
# Output: out/yaap_lhdc-<version>.zip
set -euo pipefail
export MSYS_NO_PATHCONV=1
HERE=$(cd "$(dirname "$0")/.." && pwd)
NDK=${NDK:-$(ls -d "$LOCALAPPDATA/Android/Sdk/ndk/"* 2>/dev/null | sort -V | tail -1)}
NB=$(ls -d "$NDK"/toolchains/llvm/prebuilt/*/bin | head -1)
CC=$NB/clang; [ -x "$CC.exe" ] && CC=$CC.exe
ver=$(sed -n 's/^version=//p' "$HERE/module/module.prop")
BLOB=$HERE/module/blobs/audio.bluetooth_qti.default.so
BLOB_SHA=$(sed -n 's/^HAL_BLOB_SHA256=//p' "$HERE/module/common.sh")
die() { echo "build: $*" >&2; exit 1; }
[ "$(sha256sum "$BLOB" 2>/dev/null | cut -d' ' -f1)" = "$BLOB_SHA" ] ||
    die "$BLOB missing or not sha256 $BLOB_SHA: run tools/extract_blob.sh <OxygenOS 16 CPH2581_11.F.54 OTA zip>"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$HERE/build"
wp() { cygpath -w "$1" 2>/dev/null || echo "$1"; }   # Windows clang needs Windows paths
"$CC" --target=aarch64-linux-android29 -O2 -Wall -Wextra -Werror -static -s \
    -o "$(wp "$HERE/build/lhdcpatch")" "$(wp "$HERE/src/lhdcpatch.c")" || die "compile failed"
echo "lhdcpatch  $(sha256sum "$HERE/build/lhdcpatch" | cut -d' ' -f1)"

if [ -n "${TEST_LIB:-}" ]; then
    # host build (WSL gcc on Windows) on a real library: must find exactly one site
    w() { local p; p=$(cygpath -m "$1"); echo "/mnt/$(echo "${p:0:1}" | tr A-Z a-z)${p:2}"; }
    if command -v cygpath >/dev/null 2>&1; then
        wsl -e sh -c "gcc -O2 -Wall -o /tmp/lhdcpatch.host '$(w "$HERE/src/lhdcpatch.c")' && /tmp/lhdcpatch.host find '$(w "$TEST_LIB")'"
    else
        gcc -O2 -Wall -o "$work/host" "$HERE/src/lhdcpatch.c" && "$work/host" find "$TEST_LIB"
    fi || die "lhdcpatch find failed on $TEST_LIB"
fi

stage=$work/stage
mkdir -p "$stage/bin"
cp -r "$HERE/module/." "$stage/"
cp "$HERE/build/lhdcpatch" "$stage/bin/lhdcpatch"
: > "$stage/skip_mount"
# LF only: the scripts run in ash on the phone
for f in "$stage"/*.sh "$stage/module.prop" "$stage/bluetooth_module.xml"; do sed -i 's/\r$//' "$f"; done

zip=$HERE/out/yaap_lhdc-$ver.zip
mkdir -p "$HERE/out"; rm -f "$zip"
if [ -x /c/Windows/System32/tar.exe ]; then
    (cd "$stage" && /c/Windows/System32/tar.exe -a -c -f "$(cygpath -w "$zip")" *)
else
    (cd "$stage" && zip -qr "$zip" .)
fi
echo "zip        $zip ($(stat -c %s "$zip") bytes, sha256 $(sha256sum "$zip" | cut -d' ' -f1))"
