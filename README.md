# ePhone

ePhone is a SwiftUI iPhone app that creates and boots virtual smartphones inside
realistic hardware bezels. It supports seven platforms:

| Brand | Platform | Guest architecture | Firmware |
| --- | --- | --- | --- |
| iPhone | iPhone OS / Classic iOS | ARM (qemu-ios) | `.ipsw` |
| Android | Pixel / LineageOS | ARM64 | `.img` |
| Xiaomi | HyperOS | ARM64 | `.img` |
| Samsung | One UI | ARM64 | `.img` |
| Huawei | HarmonyOS / OpenHarmony | ARM64 | `.img` |
| Amazon | Fire OS | ARM64 | `.bin` |
| Windows Phone | Lumia | ARM32 | `.vhd` |

> **One tap creates a phone. Boot needs a QEMU core.** This repository does not
> include an emulator binary. The app runs the library, provisioning, file
> manager and JIT detector, but Boot stops with "QEMU core not linked" until a
> core is inside the signed app. See [QEMU core](#qemu-core).

The deployment target is iOS 15.0. The code uses `NavigationView`,
`ObservableObject`, `@StateObject`, `URLSession`, `FileManager`, Metal and a
small Objective-C bridge, so it builds with Xcode 15/16 and with the Swift 5.9
toolchain used by xtool.

## What works

- Device library with brand badges, snapshot thumbnails, boot, clone and delete.
- One-click creation pipeline with five live steps:
  1. isolated folder under `Documents/ePhones/<UUID>/`
  2. firmware download with percentage, transferred bytes and MB/s
  3. archive extraction (streaming ZIP/DEFLATE, XZ) and virtual disk creation
  4. brand boot files (IPSW restore plan, boot.img kernel + ramdisk, UEFI/VHD)
  5. `instance.json` and `isProvisioned = true`
- Manual import of `.ipsw`, `.img`, `.vhd`, `.iso`, `.zip` or `.xz` files.
- JIT probe (`csops` CS_DEBUGGED plus a W^X executable-memory test) with an
  automatic JIT / TCG-interpreter core choice. **JIT ON** means the W^X test
  passed; a debugger alone still shows JIT OFF. The JIT panel also reads
  `get-task-allow` from the installed provisioning profile.
- A JIT & Signing panel with plain **JIT ON** / **JIT OFF** status, StikDebug
  steps and a re-check button.
- Core Setup: lists the exact core names and folders, imports a `.dylib`,
  tests it with `dlopen` and checks for the framebuffer hook. See
  [QEMU core](#qemu-core).
- Dynamic QEMU loading. No QEMU symbol is linked at build time and no core is
  bundled.
- Live 60 fps Metal framebuffer, multi-touch injection, hardware keys,
  snapshot save/load and a floating HUD with FPS, app RAM and JIT state.
- Brand bezels: classic iPhone home button, punch-hole Android frames with a
  collapsible navigation bar, and Lumia capacitive Back / Start / Search keys.

## Build

The repository uses [XcodeGen](https://github.com/yonaskolb/XcodeGen), so the
`.xcodeproj` is generated and not committed.

```sh
brew install xcodegen
xcodegen generate
open ePhone.xcodeproj
```

Or from the command line:

```sh
xcodegen generate
xcodebuild -project ePhone.xcodeproj -scheme ePhone \
  -sdk iphoneos -configuration Release build
```

### GitHub Actions IPA

`.github/workflows/build-ipa.yml` runs on every push to `main` and on manual
dispatch. It archives the app, ad-hoc signs it with `get-task-allow`, verifies
the entitlement, and uploads `ePhone-adhoc-ipa`. A developer-signed `.ipa`
cannot be produced without your certificate, so re-sign the download with
AltStore, SideStore, Sideloadly or Xcode before installing. Use a **development
certificate**: StikDebug needs the `get-task-allow` entitlement, and
distribution or enterprise certificates do not include it.

## QEMU core

The app loads a core with `dlopen`, but no QEMU binary is committed or bundled.
**Boot cannot work in a build without one.** The in-app **Core Setup** sheet
lists the exact names and folders, imports a `.dylib` from Files and tests it.
A core picked from Files only loads on a device that allows unsigned code (for
example TrollStore); a normal install needs the core inside the signed app
bundle. Add a core built with these hooks to the app target's **Frameworks**
phase, or copy it into the app bundle's `Frameworks` directory:

```
libqemu-system-aarch64-jit.dylib     (used when JIT is active)
libqemu-system-aarch64-interp.dylib  (used without JIT)
libqemu-system-arm-jit.dylib
libqemu-system-arm-interp.dylib
```

The core must export one main entry and the framebuffer hook:

```c
int qemu_main(int argc, const char *argv[]);        /* or */
int ephone_qemu_main(int argc, const char *argv[]);
int ephone_qemu_framebuffer(EPhoneFrame *frame);
```

Optional hooks used when present:

```c
void ephone_qemu_touch(int slot, int down, int x, int y);
void ephone_qemu_key(int linuxKeyCode, int down);
void ephone_qemu_hmp(const char *command);
```

A stock qemu-ios build uses a different loader interface (`qemu_ios_*`) and a
different library name. It will not load unless it is built with these hooks.

See `ePhone/Services/QEMUBridge.h` for the frame layout and the loader order.
Without a core the UI, library, provisioner, file manager and JIT detector still
run; the screen shows a clear "QEMU core not linked" message instead of a fake
guest.

The iPhone setup writes `restore-plan.json` and a blank `nand.img`. That is a
record of the IPSW contents, not a bootable restore. A real IPSW restore is
still required before an iPhone can start.

## JIT and StikDebug

ePhone shows **JIT ON** or **JIT OFF** in the library and in the emulator. Tap
the badge to open **JIT & Signing**. The panel reports:

- whether a debugger is attached (`CS_DEBUGGED`);
- whether executable memory is available (the W^X test);
- whether `get-task-allow` is present in the installed provisioning profile;
- the profile name, team and expiry date;
- whether a QEMU core is loaded.

**JIT ON** means executable memory is open. A debugger can be attached while
JIT is still off; the panel shows the debugger and W^X rows separately.

The app declares `get-task-allow` in `project.yml`, and the CI build ad-hoc
signs the app with it. The entitlement only reaches the device when your
signing tool keeps it. AltStore, SideStore and Sideloadly sign with a
development certificate and keep it; distribution certificates do not.

To enable JIT with [StikDebug](https://github.com/StikDebug/StikDebug):

1. Install ePhone with AltStore, SideStore or Sideloadly and a development
   certificate. Open **JIT & Signing** and confirm `get-task-allow` shows
   **Present**.
2. Install StikDebug and its pairing file, and turn on LocalDevVPN.
3. In StikDebug, choose ePhone and attach the debugger. Keep StikDebug running.
4. Return to ePhone and tap **Check again**. The badge turns to
   **JIT is ON**.

StikDebug needs iOS 17.4 or later. On an older iOS version, use Xcode or another
debugger to attach. JIT only speeds up a QEMU core; it cannot boot a machine
when no core is installed.

Snapshots use the HMP `savevm` / `loadvm` commands, so the fork must provide the
monitor hook. Audio uses `-audiodev none` because iOS has no CoreAudio backend
for QEMU; the argument is present so a fork with a backend can replace it.

## Firmware

Firmware is not bundled. The catalogue in `PhoneBrandModel.swift` contains the
official download pages and two verified direct files (iPhone OS 3.1.3 and an
AOSP ARM64 GSI). Vendor pages that do not expose a direct file are marked
**SOURCE PAGE** in the create sheet: paste a direct `.zip`, `.xz`, `.img` or
`.vhd` link in **Custom URL**, or use **Manual Import**.

XZ archives are decompressed in memory and limited to 1.5 GB compressed. ZIP
extraction streams to disk and supports ZIP64.

Apple IPSWs and vendor firmware are subject to their owners' licences. Use them
only where you have the right to do so.

## Project layout

```
ePhone/
  App/                     app entry point
  Models/                  brand model, instance, manifest, library store
  Services/                QEMU bridge, engine, provisioner, extractors, disks
  Views/                   library, create sheet, bezels, display, HUD
  Utilities/               paths, metrics, colours
  Assets.xcassets          app icon and accent colour
project.yml                XcodeGen spec
.github/workflows/         IPA build
```

## Limits

- ePhone does not include an emulator binary or firmware. Both are external.
  One-tap creation works; one-tap **boot** cannot work until a core is added.
- JIT needs a debugger attach (StikDebug, Xcode or a sideload tool that lifts
  W^X). Without it the app must use the TCG interpreter core. JIT also needs a
  development signature with `get-task-allow`.
- iOS does not allow a real iOS guest to run in a sandboxed app. The qemu-ios
  path prepares the IPSW restore files (LLB, iBoot, kernelcache, DMG) and
  attaches a NAND image for the fork's restore loader; it does not bypass
  Apple's hardware restrictions.
- Always-on background emulation is not supported by iOS; the engine stops when
  the emulator view closes.
