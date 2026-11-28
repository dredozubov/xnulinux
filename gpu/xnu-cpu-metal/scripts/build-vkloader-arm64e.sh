#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VK_HDR_DIR=${VULKAN_HEADERS_INSTALL_DIR:-"$ROOT/build/vk-deps/vulkan-headers/1.4.363.0"}
job=( "${HEAVY_JOB:-$HOME/bin/heavy-job}" --local -- )
BUNDLE_SYSCONFDIR="/Library/GPUBundles/XnuCpuMetal.bundle/Contents/Resources"

export PATH="$ROOT/build/pyvenv/bin:$PATH"

build_arch() {
  local ARCH="$1"
  local BUILD_DIR="$ROOT/build/vkloader-${ARCH}"
  local PREFIX="$ROOT/build/vkloader-${ARCH}-install"
  rm -rf "$BUILD_DIR"
  "${job[@]}" cmake -G Ninja -S "$ROOT/src/Vulkan-Loader" -B "$BUILD_DIR" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER=/usr/bin/clang \
    -DCMAKE_CXX_COMPILER=/usr/bin/clang++ \
    -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DSYSCONFDIR="$BUNDLE_SYSCONFDIR" \
    -DVULKAN_HEADERS_INSTALL_DIR="$VK_HDR_DIR" \
    -DBUILD_TESTS=OFF
  "${job[@]}" ninja -C "$BUILD_DIR" -j2 install
  install_name_tool -id "@rpath/libvulkan.1.dylib" "$PREFIX/lib/libvulkan.1.dylib"
  codesign -s - --force "$PREFIX/lib/libvulkan.1.dylib" 2>/dev/null || true
  file "$PREFIX/lib/libvulkan.1.dylib"
  otool -L "$PREFIX/lib/libvulkan.1.dylib"
}

build_arch arm64
build_arch arm64e
