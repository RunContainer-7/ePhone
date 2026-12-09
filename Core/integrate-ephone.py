#!/usr/bin/env python3
"""Wire the ePhone adapter into a QEMU source tree.

Usage: integrate-ephone.py <qemu source>
"""

import pathlib
import sys

qemu = pathlib.Path(sys.argv[1])

# 1. Build the adapter into the system emulator.
meson = qemu / "ui" / "meson.build"
text = meson.read_text()
if "ephone-adapter.c" not in text:
    anchor = "system_ss.add(files(\n"
    if anchor not in text:
        raise SystemExit("ui/meson.build: system_ss.add(files( not found")
    text = text.replace(anchor, anchor + "  'ephone-adapter.c',\n", 1)
    meson.write_text(text)
    print("ui/meson.build: added ephone-adapter.c")
else:
    print("ui/meson.build: already wired")

# 2. Export the app-facing entry points from the shared library.
symbols = qemu / "system" / "qemu.symbols"
text = symbols.read_text()
wanted = [
    "qemu_main",
    "ephone_qemu_framebuffer",
    "ephone_qemu_touch",
    "ephone_qemu_key",
    "ephone_qemu_quit",
    "ephone_qemu_is_interpreter",
]
missing = [name for name in wanted if f"  {name};" not in text]
if missing:
    if not text.lstrip().startswith("{"):
        raise SystemExit("system/qemu.symbols: unexpected shape")
    index = text.index("{") + 1
    text = text[:index] + "\n" + "".join(f"  {name};\n" for name in missing) + text[index:].lstrip("\n")
    symbols.write_text(text)
    print(f"system/qemu.symbols: exported {len(missing)} ePhone symbols")
else:
    print("system/qemu.symbols: already exported")
