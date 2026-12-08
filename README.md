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
  automatic JIT / TCG-interpreter core choice.
- Dynamic QEMU loading. No QEMU symbol is linked at build time.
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
dispatch. It archives the app without code signing and uploads
`ePhone-unsigned-ipa` (a signed `.ipa` cannot be produced without your
certificate). Sign the downloaded IPA with AltStore, Sideloadly or Xcode
before installing.

## QEMU core

The app is ready to link against `libqemu-system-aarch64` and
`libqemu-system-arm`, but no QEMU binary is committed here. Add the built
libraries from a qemu-ios fork to the app target's **Frameworks** phase, or copy
them into the app bundle's `Frameworks` directory:

```
libqemu-system-aarch64-jit.dylib     (used when JIT is active)
libqemu-system-aarch64-interp.dylib  (used without JIT)
libqemu-system-arm-jit.dylib
libqemu-system-arm-interp.dylib
```

The core must export:

```c
int qemu_main(int argc, const char *argv[]);
```

Optional hooks used when present:

```c
int  ephone_qemu_framebuffer(EPhoneFrame *frame);
void ephone_qemu_touch(int slot, int down, int x, int y);
void ephone_qemu_key(int linuxKeyCode, int down);
void ephone_qemu_hmp(const char *command);
```

See `ePhone/Services/QEMUBridge.h` for the frame layout and the loader order.
Without a core the UI, library, provisioner, file manager and JIT detector still
run; the screen shows a clear "QEMU core not linked" message instead of a fake
guest.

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
- JIT needs a debugger attach (StikDebug, Xcode or a sideload tool that lifts
  W^X). Without it the app must use the TCG interpreter core.
- iOS does not allow a real iOS guest to run in a sandboxed app. The qemu-ios
  path prepares the IPSW restore files (LLB, iBoot, kernelcache, DMG) and
  attaches a NAND image for the fork's restore loader; it does not bypass
  Apple's hardware restrictions.
- Always-on background emulation is not supported by iOS; the engine stops when
  the emulator view closes.
