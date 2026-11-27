#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the DroidVM Linux toolchain and the xnu-12377 kernel from source.
set -ex -o pipefail
POC=$(cd "$(dirname "$0")/.." && pwd)
export DEBIAN_FRONTEND=noninteractive
as_root=()
if (( EUID != 0 )); then as_root=(sudo -E); fi
. /etc/os-release
extra_packages=()
case "$ID:$VERSION_CODENAME" in
  debian:trixie)
    "${as_root[@]}" apt-get update -qq
    if ! apt-cache show clang-21 >/dev/null 2>&1; then
      echo 'deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian trixie-backports main' |
        "${as_root[@]}" tee /etc/apt/sources.list.d/xnulinux-backports.list >/dev/null
      "${as_root[@]}" apt-get update -qq
    fi
    ;;
  ubuntu:noble)
    if [ ! -x /usr/lib/llvm-21/bin/clang ]; then
      wget -qO- https://apt.llvm.org/llvm-snapshot.gpg.key |
        "${as_root[@]}" tee /usr/share/keyrings/xnulinux-llvm.asc >/dev/null
      echo 'deb [signed-by=/usr/share/keyrings/xnulinux-llvm.asc] https://apt.llvm.org/noble/ llvm-toolchain-noble-21 main' |
        "${as_root[@]}" tee /etc/apt/sources.list.d/llvm21.list >/dev/null
    fi
    "${as_root[@]}" apt-get update -qq
    extra_packages+=(p7zip-full)
    ;;
  *)
    if [ ! -x /usr/lib/llvm-21/bin/clang ]; then
      echo "Install LLVM 21 for $ID $VERSION_CODENAME before building XNU." >&2
      exit 1
    fi
    ;;
esac
if [ -n "${APPLE_KC_OUTPUT:-}" ]; then
  if [ -n "${KERNEL_MACHO_OUTPUT:-}" ]; then
    echo 'Select either APPLE_KC_OUTPUT or KERNEL_MACHO_OUTPUT' >&2
    exit 2
  fi
  extra_packages+=(lzfse)
elif [ -z "${KERNEL_MACHO_OUTPUT:-}" ]; then
  extra_packages+=("linux-headers-$(uname -r)")
fi
"${as_root[@]}" apt-get install -y -qq build-essential autoconf automake libtool pkg-config git python3 python3-yaml python3-packaging \
  cmake ninja-build meson bison flex m4 unifdef tcsh pax libbsd-dev uuid-dev libssl-dev zlib1g-dev cpio xz-utils zstd llvm-21 clang-21 lld-21 \
  libmd-dev 7zip "${extra_packages[@]}" >/dev/null
dvm_url=https://github.com/Droid-VM/macOS-DroidVM
DVM=${DVM:-$HOME/w/dvm${DVM_REV:+-$DVM_REV}}
mkdir -p "$(dirname "$DVM")"
if [ -n "${DVM_REV:-}" ]; then
  if [ ! -e "$DVM" ]; then
    (
      checkout=$(mktemp -d "${DVM}.XXXXXX")
      trap 'rm -rf "$checkout"' EXIT
      git -C "$checkout" init -q
      git -C "$checkout" remote add origin "$dvm_url"
      git -C "$checkout" fetch -q --depth=1 origin "$DVM_REV"
      git -C "$checkout" checkout -q --detach FETCH_HEAD
      python3 -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$checkout" "$DVM"
    )
  fi
  if [ "$(git -C "$DVM" rev-parse --verify HEAD)" != "$DVM_REV" ]; then
    echo "Expected DroidVM $DVM_REV in $DVM. Set DVM to a fresh path to build this revision." >&2
    exit 1
  fi
else
  [ -d "$DVM" ] || git clone -q "$dvm_url" "$DVM"
fi
cd "$DVM"
export DVM="$PWD"
if [ -n "${APPLE_KC_OUTPUT:-}" ]; then
  # im4p reads the ZIP directory and the selected member via HTTP ranges.
  # Publish a cache only after the entire member has been decoded.
  ipsw=$(python3 -c 'import json; print(json.load(open("configs/macos-27.2-26B123.json"))["ipsw"]["url"])')
  mkdir -p out/kc
  (
    kernelcache=$(mktemp out/kc/kc27.bin.XXXXXX)
    trap 'rm -f "$kernelcache"' EXIT
    python3 "$POC/scripts/apple-kc/im4p.py" "$ipsw" "$kernelcache" kernelcache.release.vma2
    mv "$kernelcache" out/kc/kc27.bin
  )
fi
python3 - <<'PY'
import platform
p='scripts/setup-env.py'; s=open(p).read()
a=s.find("    apple = linux / 'appleclang'"); b=s.find("    # bin26: the kernel's adapters")
marker="    # (xnupoc) no Darling/AppleClang: native_compile builds the kernel with host LLVM\n"
if a >= 0 and b > a:
    s=s[:a]+marker+s[b:]
    open(p,'w').write(s)
elif b < 0 or a >= 0 or not s[:b].endswith(marker):
    raise SystemExit(f"{p}: could not identify the Darling setup block for a native LLVM build")
s=open(p).read()
# arm64 host: the committed gunyah-linux.mk names x86_64 multiarch paths
k="    (X / 'gunyah-linux.mk').write_text('\\n'.join(lines) + '\\n')"
if platform.machine() == 'aarch64' and k in s and 'aarch64-linux-gnu' not in s:
    s=s.replace(k, k.replace("'\\n'.join(lines)", "'\\n'.join(lines).replace('x86_64-linux-gnu', 'aarch64-linux-gnu')"))
    open(p,'w').write(s)
PY
# cctools' foreign mach/machine headers know x86 only; host tools (kextsymboltool, ...) only need LP64 types.
# Patched once the toolchain step has fetched them.
patch_cctools() {
  local d f T
  for d in $(find toolchains -type d -path '*/cctools/include/foreign' 2>/dev/null); do
    for f in $(grep -rl -E 'defined *\(__x86_64__\)' "$d"); do
      grep -q __aarch64__ "$f" || sed -i 's/defined *(__x86_64__)/defined(__x86_64__) || defined(__aarch64__)/g' "$f"
    done
    T=$d/mach/thread_status.h
    grep -q 'xnupoc' "$T" || sed -i 's|^typedef\tnatural_t\tthread_state_data_t\[THREAD_STATE_MAX\];|#ifndef THREAD_STATE_MAX /* xnupoc: aarch64 host */\n#define THREAD_STATE_MAX 144\n#endif\n&|' "$T"
    grep -n -B3 'thread_state_data_t\[' "$T"
  done
}
python3 scripts/setup-env.py toolchain --jobs "${JOBS:-12}"
if [ "$(uname -m)" = aarch64 ]; then patch_cctools; fi
# libclang_rt.cc_kext comes from the CLTools package (unpacked only; Darling is not needed for it)
A=toolchains/linux/appleclang; mkdir -p $A
python3 compat/xnu-linux/scripts/setup-appleclang.py fetch --directory $A
[ -d $A/apple-tools ] || python3 compat/xnu-linux/scripts/setup-appleclang.py extract --directory $A
ls $A/apple-tools/Library/Developer/CommandLineTools/usr/lib/clang/*/lib/darwin/ | grep cc_kext
# the k27 tree first (setup-env's x12377 step makes it and runs its installhdrs at once), for decomment: it keeps getc()
# in a char, so EOF never matches where char is unsigned (aarch64) and it spins forever
python3 -c "import importlib.util as u; s = u.spec_from_file_location('setup_env', 'scripts/setup-env.py'); m = u.module_from_spec(s); s.loader.exec_module(m); m.kernel_tree()"
D=out/k27/xnu/SETUP/decomment/decomment.c
sed -i -E 's/^([[:space:]]*)char([[:space:]]+bufchar;)/\1int\2/' $D
grep -qE '^[[:space:]]*int[[:space:]]+bufchar;' $D || { echo "decomment.c: no int bufchar after the patch" >&2; exit 1; }
rm -f out/x12377/build/xnu/hdrs-obj/SETUP/decomment/decomment
python3 scripts/setup-env.py x12377 --jobs "${JOBS:-12}"
# the first kernel build is the rebuild's: xnu-patches and xnulinux's corecrypto go into the tree before anything of it
# is compiled (XNU's own corecrypto never is)
bash "$POC"/scripts/vm-xnu-rebuild.sh
