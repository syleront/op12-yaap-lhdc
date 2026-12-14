#!/bin/sh
# Extracts the one proprietary file the module ships, OxygenOS's Qualcomm Bluetooth audio HAL, from the
# OxygenOS 16 OTA it was taken from, into module/blobs/ (git-ignored), and checks its sha256.
#
#   tools/extract_blob.sh <OxygenOS16_CPH2581_11.F.54_OTA_full.zip> [payload-dumper-go]
#
# Needs: payload-dumper-go (https://github.com/ssut/payload-dumper-go) and fsck.erofs (erofs-utils).
# On Windows run it in WSL. Works in a temporary directory (~1.5 GB) next to the output and removes it.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
OTA=${1:?usage: $0 <OxygenOS16_CPH2581_11.F.54_OTA_full.zip> [payload-dumper-go]}
PDG=${2:-payload-dumper-go}
FILE=lib64/hw/audio.bluetooth_qti.default.so
SHA=db699f09cb8364304859bc7cbc86a17d5fc9bf0b97d4317dcfab4276c01a920b
OUT=${BLOB_OUT:-$HERE/module/blobs/audio.bluetooth_qti.default.so}

work=$(mktemp -d "$HERE/build/blob.XXXXXX" 2>/dev/null || { mkdir -p "$HERE/build"; mktemp -d "$HERE/build/blob.XXXXXX"; })
trap 'rm -rf "$work"' EXIT
echo "extracting the vendor partition from $OTA"
"$PDG" -p vendor -o "$work" "$OTA" >/dev/null
echo "extracting $FILE from vendor.img"
fsck.erofs --extract="$work/vendor" "$work/vendor.img" >/dev/null 2>&1 || true
[ -f "$work/vendor/$FILE" ] || { echo "error: $FILE not found in vendor.img"; exit 1; }
got=$(sha256sum "$work/vendor/$FILE" | cut -d' ' -f1)
[ "$got" = "$SHA" ] || { echo "error: $FILE has sha256 $got, expected $SHA (a different OxygenOS build?)"; exit 1; }
mkdir -p "$(dirname "$OUT")"
cp "$work/vendor/$FILE" "$OUT"
echo "ok: $OUT ($SHA)"
