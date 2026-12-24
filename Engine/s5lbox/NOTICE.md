# Notice — vendored S5LBox code

This folder contains code from **S5LBox** by j0shua-SYSON:

- Project: https://github.com/j0shua-SYSON/S5LBox
- Licence: MIT (see `LICENSE` in this folder)
- Snapshot: main branch, commit fetched 2026-12-24

## What was copied

Upstream files are kept byte-for-byte except for one portability edit noted
below.

| Folder | Upstream path | Contents |
| --- | --- | --- |
| `core/include/` | `core/include/` | S5L8900 SoC, ARMv6 CPU, MMU, devices, firmware loaders, bring-up headers |
| `core/src/` | `core/src/` (without `core/src/jit/`) | Portable C11 emulator core, 49 `.c` files |
| `app/` | `app/Sources/*.c`, `*.h`, `*.inc` | Portable firmware import, rootfs work-image, bring-up glue and guest helpers (the Objective-C `*.m` files are not copied) |
| `tools/` | selected `tools/*.c` and all `tools/*.h` | `ios3_bringup_gate.c`, `ios3_kernel_patch.c`, `guest_patch.c`, `file_block.c`, `rootfs_work.c`, `ios3_hle.c`, `payload_tar.c`, `net_host.c`, `sha256.c` |

Left out on purpose:

- `core/src/jit/` (the experimental dynamic recompiler; S5LBox's own app
  excludes it and runs the interpreter).
- `app/Sources/VMJitProbe.c` (host-only JIT probe, needs `MAP_ANON`).
- All Objective-C app files, assets, resources, guest packages and
  `tools/bootkernel.c` (desktop diagnostics harness).
- Firmware. No Apple firmware is included. The importer reads an IPSW the user
  supplies; `app/VMFirmwareKeys.c` carries the public 7E18 keys transcribed from
  The Apple Wiki, as in upstream.

Total vendored text: about 94,000 lines in 92 `.c` files plus headers.

## Changes made to upstream files

Only one file was edited, for strict `-std=c11` builds on Linux and Darwin:

- `tools/net_host.c`: added a `_POSIX_C_SOURCE 200809L` guard and
  `#include <sys/select.h>` in the non-Windows branch so `fd_set` and
  `getaddrinfo` are declared. No behaviour change.

All other upstream files are unchanged. Upstream copyright notices stay at the
top of each file.

## New files (ePhone code, not upstream)

- `s5l_iphone.h` / `s5l_iphone.c`: a small C API around the vendored code.
  It calls upstream functions to import an IPSW, make the writable root
  filesystem, start the S5L8900 machine, run it and expose screen, console,
  touch and buttons. It adds no emulator logic.
- `tests/host_boot.c`: optional host CLI used to verify the vendored code on a
  computer. Not part of the iOS target.
- `README.md`, `NOTICE.md`.

The S5LBox project is independent and is not affiliated with or endorsed by
Apple. ePhone is also not affiliated with Apple.
