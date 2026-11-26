#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Fit the source kernel's executable text before its fixed __KLD slot.

With a script output, read DroidVM's generated linker arguments on stdin and
emit a segaddrs.sh for the relink if required. With no output, check the result.
"""
import json
import shlex
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'kclink'))
from macho import Image, KC_PAGE

kernel = Image(Path(sys.argv[1]).read_bytes())
text, kld = kernel.segment('__TEXT_EXEC'), kernel.segment('__KLD')
if text.vmaddr + text.vmsize <= kld.vmaddr:
    sys.exit(0)
if len(sys.argv) != 4:
    sys.exit("kernel __TEXT_EXEC still overlaps __KLD after relink")
layout = json.loads(Path(sys.argv[2]).read_text())
regions = {name: int(off, 16) for name, off, *_ in layout['segments']}
args = shlex.split(sys.stdin.read())
prefix = '-Wl,-segaddr,__TEXT_EXEC,'
old = f'{prefix}{text.vmaddr:#x}'
if args.count(old) != 1:
    sys.exit("kernel __TEXT_EXEC address differs from the linker arguments")
# The kernel's __TEXT is placed just after the outer fileset header.
base = kernel.segment('__TEXT').vmaddr - int(layout['kernel_header'], 16)
addr = (kld.vmaddr - text.vmsize - KC_PAGE) & -KC_PAGE
if addr < base + regions['__TEXT_EXEC']:
    sys.exit("source kernel text exceeds the entire free collection's executable slot")
args[args.index(old)] = f'{prefix}{addr:#x}'
Path(sys.argv[3]).write_text("printf '%s\\n' " + shlex.quote(' '.join(args)) + '\n')
print(f'moving kernel __TEXT_EXEC from {text.vmaddr:#x} to {addr:#x} before __KLD {kld.vmaddr:#x}')
