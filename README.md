<p align="center">
  <img src="docs/assets/icon.png" alt="ePhone app icon" width="180" height="180">
</p>

# ePhone - Universal Smartphone Emulator.

**Virtual phones on your iPhone.**

ePhone is a free app for iPhone and iPad, with its source on GitHub. It lets
you create virtual smartphones and run them on your screen. Pick a brand tile,
tap once, and the app downloads a real phone system, checks it, unpacks it and
places it inside a phone body. From there you can boot it, touch it, change its
memory, clone it or delete it.

There are 16 tiles: Xubit, iPhone, Android, Linux, Xiaomi, Samsung,
OnePlus, OPPO, Tecno, Infinix, Huawei, Palm, Alcatel, BlackBerry, Windows Phone
and Amazon. The iPhone tile opens a small test engine of our own; the other 15
tiles download a system in one tap.

ePhone is experimental. Several systems boot and draw their screens in PC
tests, but no guest system has finished a full boot on a physical iPhone yet.
Treat each phone as a preview and a project to build on. The
[docs](https://ephone-ios.github.io/ePhone/) show the current state of every
system.

## What you can run

| Tile | System | Where it stands |
| --- | --- | --- |
| Xubit | QuantumOS 1.0, this project's own free phone system (16 MB) | Boots in the PC test and opens its apps. The easiest first try. |
| Android (Pixel) | LineageOS 24 | Experimental; 1.12 GB download. |
| Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix | HyperOS 2, One UI 8, OxygenOS 16, ColorOS 16, HiOS 15, XOS 14 (unofficial GSI ports) | Experimental; each attaches to the LineageOS base and needs two settings in its boot menu. |
| Huawei | OpenHarmony 7.0 | Experimental; ready ARM64 QEMU package. |
| Linux | Ubuntu Touch by UBports (x86-64 QEMU image, about 1.2 GB), or your own Linux disk | The preset boots on the x86 core (PC test reached the text login prompt; graphical shell and iPhone boot not seen yet). Imported disks boot through the bundled UEFI firmware. |
| Palm | webOS (LuneOS x86-64 emulator disk, 548 MB ZIP) | Boots on the x86 core; a PC test reached the LuneOS 1.0 login prompt on the virtio-gpu display and `default-webos.target` (webOS card UI not seen yet). |
| BlackBerry | BlackBerry 10 Device Simulator (x86 VMware disk, unpacked from its 1.1 GB installer) | Unpacks the simulator disk on the phone for the x86 core (starts at about 1.9 GB, can grow to 8 GB). No boot seen yet. |
| Alcatel, Amazon | Firefox OS 1.3, Fire OS 8 update | Real files, kept as plain files. No boot yet. |
| Windows Phone | Windows 10 Mobile 14393 (x86) | A PC test reached the Start screen. Very slow on iPhone. |
| iPhone | ePhone's own test engine and kernel loader | A hardware test, not an iPhone OS boot. |

## How it works

ePhone does not carry any phone system inside the app. When you create a
phone, it downloads the system from its public home, checks the file and
unpacks it into a folder on your iPhone. The archive is deleted again as soon
as it unpacks, so only the ready-to-run phone stays.

- **Create:** choose a brand and tap Create. A progress bar shows each step.
- **Boot:** a real emulator starts inside the phone body, with live screen
  output, touch and the phone's keys. The engines for ARM and x86 are bundled
  in the IPA, so Boot works with or without JIT, as often as you like.
- **JIT is optional:** a helper app called StikDebug can prepare faster JIT
  memory on some iPhones. Without it, phones run in a slower interpreter and
  still work.
- **Memory:** ePhone reads your iPhone model and recommends safe RAM values,
  so iOS is less likely to stop the app when a phone starts.

## Get ePhone

Download the free IPA from the
[download page](https://ephone-ios.github.io/ePhone/download.html).
The current version is 2.2.6, build 65. It needs iOS 15.0 or later.

The IPA is ad-hoc signed, so sign it again before you install it. Use
AltStore, SideStore, Sideloadly, Feather or Scarlet with your own Apple ID, or
use Xcode. TrollStore and LiveContainer also work on supported iOS versions.
Pick a **development certificate** if you want to try JIT.

New to ePhone? The
[getting started guide](https://ephone-ios.github.io/ePhone/getting-started.html)
walks you through your first phone. Start with Xubit: it is small and quick.

## Good to know

- **Space:** totals include the ePhone app (about 452 MB installed). Xubit needs
  about 1.3 GB, Ubuntu Touch 7.2 GB, LuneOS 3.0 GB, BlackBerry 10 5.1 GB,
  LineageOS 24 4.1 GB, Fire OS 8 2.2 GB,
  Windows 10 Mobile 6.2 GB and the GSI presets 10.7 to 22.3 GB. ePhone checks
  free space before the first download and tells you when to free some. The
  [space table](https://ephone-ios.github.io/ePhone/data.html#space) lists every
  phone and what stays on the iPhone.
- **GSI boot menu:** in the LineageOS boot menu, set SELinux to Permissive and
  choose Boot GSI from `/dev/block/vdc`.
- **Image sources:** ePhone links to images on their public homes or uses a
  file you supply. The owner's terms still apply, so only use images you are
  allowed to use. The
  [images page](https://ephone-ios.github.io/ePhone/images.html) lists every
  source and checksum.
- **No audio and no snapshots.** Phones stop when you leave the emulator screen,
  because iOS does not let them run in the background.
- **Delete and reinstall.** If you run onto an issue with ePhone taking way too much storage, or partial download did not auto delete, please report the bug in the discord server, or just delete ePhone and reinstall it, make sure to delete data folder.
- **JIT:** We *HIGHLY* recommend you to use JIT (From either AltServer, StikDebug, SideStore (If iOS version supports) or any other JIT enabler you have). This ensures the phone you are emulating is not sluggish and runs at a smooth speed. Without JIT, the interpreter is used instead as a fallback by default, which is roughly 10-20x slower and makes the smartphone lag.

## Build from source

The project uses [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate
the Xcode project:

```sh
brew install xcodegen
xcodegen generate
open ePhone.xcodeproj
```

The original engine and the archive reader also have small tests that run on
any computer:

```sh
bash scripts/test-engine.sh
python3 scripts/test_tar_gz.py
```

A build you make yourself has no emulator inside it until you add the engine
files. The IPA from the download page already includes them, and GitHub Actions
rebuilds it when the app changes. To add the engines yourself, see
[how the engine loads](https://ephone-ios.github.io/ePhone/core.html#loader)
and the [build guide](https://ephone-ios.github.io/ePhone/build.html).

## Inside the project

ePhone uses [QEMU](https://www.qemu.org/) (built for iOS with
[UTM](https://github.com/utmapp/UTM) and Husk) for Android phones, imported
Linux disks and Windows Phone, plus a small ARM engine of its own for the
iPhone tile. QuantumOS, the Xubit system, is also made by this project.

```
ePhone/      the app: screens, phone library, downloader, emulator bridge
Engine/      the small ARM test engine for the iPhone tile
Core/        the QEMU build recipe and adapter
QuantumOS/   the QuantumOS system and its apps
docs/        the documentation site and the IPA download
```

The docs live at <https://ephone-ios.github.io/ePhone/>. To edit them locally,
run `python3 scripts/docs-tool.py index` and `python3 scripts/docs-tool.py check`.

## Credits

ePhone stands on free software from other people: QEMU, UTM, Husk, EDK2,
SeaBIOS, UBports, the LineageOS 24 QEMU build by jqssun, OpenHarmony and more.
The full list, with licences, is on the
[credits page](https://ephone-ios.github.io/ePhone/credits.html).

## License

The QEMU engines and the ePhone adapter are GPL-2.0-or-later. The repository
has no separate LICENSE file for the Swift app code yet, so do not assume it is
MIT or public domain. See the
[credits page](https://ephone-ios.github.io/ePhone/credits.html#app-license).
