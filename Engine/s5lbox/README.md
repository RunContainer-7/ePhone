# S5LBox engine for the ePhone iPhone tile

This folder brings S5LBox's MIT-licensed S5L8900 / ARMv6 emulator and its
portable iPhone OS 3.1.3 boot path into ePhone. See `NOTICE.md` for provenance
and the list of vendored files; `LICENSE` is S5LBox's MIT licence.

## Layout

```
core/include, core/src   S5LBox emulator core: ARMv6 CPU, MMU, S5L8900 SoC,
                         display, touch, buttons, NAND, USB, audio, bring-up
app/                     portable firmware importer, work-image builder,
                         boot glue, guest helpers (C only)
tools/                   bring-up gate, kernel patch, rootfs work image, ...
s5l_iphone.h / .c        ePhone's small opaque-handle API around the above
tests/host_boot.c        optional host command-line check (not for iOS)
```

## API

Include `s5l_iphone.h`.

- `s5l_iphone_import_ipsw(...)` — reads an iPhone1,2 iPhone OS 3.1.3 (7E18)
  IPSW and writes `kernel.macho`, `devicetree.bin`, `rootfs.img` and the
  import policy record into the firmware folder. Uses the public 7E18 keys
  already in `app/VMFirmwareKeys.c`. Reports progress and supports cancel.
- `s5l_iphone_probe(fw, work, ...)` — returns `INCOMPLETE`,
  `NEEDS_WORK_IMAGE` or `READY`.
- `s5l_iphone_provision(fw, work, ...)` — makes `work/rootfs-work.img`
  (466,825,216 bytes, copied and grown about 450 MB). Run off the main thread.
- `s5l_iphone_create/start/run/destroy` — boots the machine, runs bounded
  instruction chunks and reports `RUNNING`, `HALTED` or `FAULT`, with a status
  line and retired instruction count.
- `s5l_iphone_copy_rgba(...)` — copies the 320x480 screen as RGBA8888.
- `s5l_iphone_console(...)` / `s5l_iphone_clear_console(...)` — UART text.
- `s5l_iphone_touch(handle, phase, x, y)` — phases 0..3 (began, moved, ended,
  cancelled), guest pixels 0..319 x 0..479.
- `s5l_iphone_button(handle, button, pressed)` — 0 Home, 1 Power, 2 Volume up,
  3 Volume down, 4 Ringer/silent.

One handle belongs to one thread: call start, run, touch, button, frame and
console from the same worker thread. Import and provision are independent and
can run on a utility queue. `run()` delivers one queued touch and one queued
button per chunk, and holds a tapped key for 60 ms so the guest debounce sees
it. The machine uses upstream's default boot options (device-tree nodes that
need MBX or SHA-1 hidden, RTC wait patch, memory-disk root on `/dev/md0`).

## Building on a computer

From this folder, with GCC or Clang:

```sh
INC="-I. -Icore/include -Icore/src -Icore/src/soc -Icore/src/arm -Iapp -Itools"
gcc -std=c11 -O2 -D_POSIX_C_SOURCE=200809L -c tests/host_boot.c $INC -o host_boot.o
# compile core/src/**/*.c, app/*.c, tools/*.c and s5l_iphone.c with the same flags
gcc -o host_boot host_boot.o *.o -lpthread -lm -lz
```

`host_boot import|probe|provision|boot [seconds]` defaults to
`/root/iPhone1,2_3.1.3_7E18_Restore.ipsw`, `/root/s5fw` and `/root/s5work`.
No `libbz2` was needed at link time. Strict `-std=c11` works on Linux x86-64;
`net_host.c` and `s5l_iphone.c` set their own POSIX feature macro.

## What was verified on the host

On Linux x86-64 (GCC, interpreter core, no JIT):

1. Import of the real Apple iPhone1,2 3.1.3 7E18 IPSW
   (`31eb8734…6438cf3`, 239,139,281 bytes) produced
   `kernel.macho` 7,942,144 bytes, `devicetree.bin` 40,544 bytes and
   `rootfs.img` 433,274,880 bytes, all verified against the upstream
   reference hashes.
2. Provision produced `rootfs-work.img` of 466,825,216 bytes.
3. Boot started the XNU kernel (`iPhone OS 3.1.3 kernel, root on /dev/md0`),
   printed the kernel driver log, mounted `/dev/md0` on `/`, started
   `launchd[1]`, ran `fsck`, loaded the multitouch firmware and started
   SpringBoard. `s5l_iphone_copy_rgba` returned a 320x480 frame at every
   step:
   - about 100 s: Apple logo and progress bar on black (4,076 non-black
     pixels);
   - about 180 s: the iPhone OS 3.1.3 lock screen (status bar, clock, date,
     Earth wallpaper and "slide to unlock", 91,986 non-black pixels).
4. After a few idle minutes the guest puts itself to sleep (`AppleMerlotLCD:
   enable: 0`); `s5l_iphone_copy_rgba` then returns -1 because no window is
   active, which is expected.
5. Speed was about 16-20 million guest instructions per second on the Linux
   host with the `-O1`/`-O2` interpreter (no JIT).

Touch and button calls compile and feed upstream's queues, but they were not
exercised in the host boot above; test them on a device once wired.

Not yet done here: no iOS app integration yet (Swift engine manager, tile UI,
IPSW download/import screen), no saved-state or suspend/resume, no in-app
network/audio/USB-package features. S5LBox's first-boot jailbreak and guest
package tools in Objective-C were not ported; the plain kernel boot path above
does not need them to reach userspace, but SpringBoard setup or installing
apps may. ePhone's tile needs a real device test after wiring.
