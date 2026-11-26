#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Stage SDK header links used by both the standalone and Apple collections.
set -eu
dvm=$1
includes=$2
mkdir -p "$includes/IOKit"
for sdk in "$dvm"/toolchains/sdks/*.sdk; do
    framework="$sdk/System/Library/Frameworks/Kernel.framework/Headers"
    [ -f "$framework/IOKit/hid/IOHIDDevice.h" ] || continue
    for family in hid hidsystem graphics storage; do
        ln -sfn "$framework/IOKit/$family" "$includes/IOKit/$family"
    done
    ln -sfn "$framework/HIDDriverKit" "$includes/HIDDriverKit"
    ln -sfn "$sdk/usr/include/TargetConditionals.h" "$includes/TargetConditionals.h"
    exit 0
done
echo "Missing Kernel.framework IOKit headers under $dvm/toolchains/sdks" >&2
exit 1
