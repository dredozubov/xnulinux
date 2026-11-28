#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --show-sdk-path)"
job=( "${HEAVY_JOB:-$HOME/bin/heavy-job}" --local --short -- )
VENUS_ONLY=${VENUS_ONLY:-0}
VENUS_DYLIB=${VENUS_DYLIB:-"$HOME/w/venus-darwin/out/lib/libvulkan_virtio.dylib"}
HAS_VENUS=0
[[ ! -s "$VENUS_DYLIB" ]] || HAS_VENUS=1
case "$VENUS_ONLY/$HAS_VENUS" in
    0/0|0/1|1/1) ;;
    1/0) echo "VENUS_ONLY=1 needs VENUS_DYLIB: $VENUS_DYLIB" >&2; exit 1 ;;
    *) echo "VENUS_ONLY must be 0 or 1" >&2; exit 2 ;;
esac
mkdir -p "$ROOT/build" "$ROOT/dist"
tmp=$(mktemp -d "$ROOT/build/bundle-universal.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/XnuCpuMetal.bundle"
contents="$bundle/Contents"
lib="$contents/Frameworks"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$lib" "$resources/vulkan/icd.d"
cp "$ROOT/src/xnu-cpu-metal-bundle/Info.plist" "$contents/Info.plist"

icd() {
    local name=$1 dir prefix
    for dir in "$resources" "$resources/vulkan/icd.d"; do
        prefix=../Frameworks
        [[ "$dir" == "$resources" ]] || prefix=../../../Frameworks
        cat >"$dir/${name}_icd.aarch64.json" <<EOF
{
    "file_format_version": "1.0.1",
    "ICD": {
        "api_version": "1.4.363",
        "library_arch": "64",
        "library_path": "$prefix/libvulkan_$name.dylib"
    }
}
EOF
    done
}
universal() {
    "${job[@]}" lipo -create "$2" "$3" -output "$1"
}
universal "$lib/libxnu_m2v.dylib" "$ROOT/dist/m2v/lib/libxnu_m2v.dylib" "$ROOT/dist/m2v-arm64e/lib/libxnu_m2v.dylib"
universal "$lib/libvulkan.1.dylib" "$ROOT/build/vkloader-arm64-install/lib/libvulkan.1.dylib" "$ROOT/build/vkloader-arm64e-install/lib/libvulkan.1.dylib"
if [[ $VENUS_ONLY == 0 ]]; then
    universal "$lib/libvulkan_lvp.dylib" "$ROOT/dist/lavapipe/lib/libvulkan_lvp.dylib" "$ROOT/dist/lavapipe-arm64e/lib/libvulkan_lvp.dylib"
    icd lvp
fi
if [[ $HAS_VENUS == 1 ]]; then
    cp "$VENUS_DYLIB" "$lib/libvulkan_virtio.dylib"
    chmod u+w "$lib/libvulkan_virtio.dylib"
    install_name_tool -id '@rpath/libvulkan_virtio.dylib' "$lib/libvulkan_virtio.dylib"
    icd virtio
    "${job[@]}" glslc "$ROOT/../venus/test/compute.comp" -o "$resources/compute.spv"
fi
for arch in arm64 arm64e; do
    "${job[@]}" /usr/bin/clang++ -arch "$arch" -bundle -O2 -std=c++20 -fobjc-arc \
        -isysroot "$SDK" -F"$SDK/System/Library/PrivateFrameworks" \
        -I"$ROOT/dist/m2v/include" -I"$ROOT/src/xnu-cpu-metal-bundle" \
        "$ROOT/src/xnu-cpu-metal-bundle/XnuCpuMetalPlugin.mm" \
        -L"$lib" -lxnu_m2v -Wl,-rpath,@loader_path/../Frameworks \
        -framework Foundation -framework Metal -framework IOKit -framework IOSurface -framework IOGPU \
        -o "$tmp/plugin.$arch"
done
universal "$contents/MacOS/XnuCpuMetal" "$tmp/plugin.arm64" "$tmp/plugin.arm64e"
for file in "$lib"/*.dylib "$contents/MacOS/XnuCpuMetal"; do
    lipo -info "$file"
    case "$(lipo -archs "$file")" in
        "arm64 arm64e"|"arm64e arm64") ;;
        *) echo "Expected arm64 and arm64e slices in $file" >&2; exit 1 ;;
    esac
    otool -arch all -L "$file"
    codesign --force -s - "$file"
done
codesign --force -s - "$bundle"
codesign --verify --deep --strict --all-architectures --verbose=2 "$bundle"
rm -rf "$ROOT/dist/XnuCpuMetal.bundle"
mv "$bundle" "$ROOT/dist/XnuCpuMetal.bundle"
