<p align="center">
  <img src="docs/assets/icon.png" alt="ePhone app icon" width="180" height="180">
</p>

# ePhone — virtual phones on your iPhone

## Universal Smartphone Emulator.

ePhone is a free app for iPhone and iPad that runs virtual phones right on your screen. Pick a brand, tap Create, and ePhone downloads a real phone system, checks it, unpacks it and puts it inside a phone body. From there you can boot it, touch it, adjust its memory, clone it or delete it. The source is on GitHub.

There are 16 tiles: Xubit, iPhone, Android, Linux, Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix, Huawei, Palm, Alcatel, BlackBerry, Windows Phone and Amazon. Most of them download a ready system in one tap. The iPhone tile runs real iPhone OS 3.1.3 with the S5LBox S5L8900 engine; it downloads Apple's iPhone 3G firmware, or you can import your own IPSW.

Some phones are ready to try today and others are experimental. The table below shows where each one stands, and the [docs](https://ephone-ios.github.io/ePhone/) go into detail for every system.

## What you can run

| Tile | System | Where it stands |
| --- | --- | --- |
| Xubit | QuantumOS 1.0, this project's own free phone system (16 MB) | Boots to the home screen and opens its apps. The easiest first try. |
| Android (Pixel) | LineageOS 24 | Experimental; 1.12 GB download. |
| Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix | HyperOS 2, One UI 8, OxygenOS 16, ColorOS 16, HiOS 15, XOS 14 (unofficial GSI ports) | Experimental; each adds a vendor image on top of the LineageOS base and needs two steps in the boot menu. |
| Huawei | OpenHarmony 7.0 | Experimental; ready ARM64 QEMU package. |
| Linux | Ubuntu Touch by UBports (x86-64 QEMU image, about 1.2 GB), or your own Linux disk | Experimental. Ubuntu Touch reaches a text login prompt; the graphical shell is still in progress. Imported disks boot through the bundled UEFI firmware. |
| Palm | webOS (LuneOS x86-64 emulator disk, 548 MB ZIP) | Experimental. Reaches the LuneOS text login prompt; the webOS card UI is still in progress. |
| BlackBerry | BlackBerry 10 Device Simulator (x86 VMware disk, unpacked from its 1.1 GB installer) | Experimental. The disk is prepared on the phone for the x86 core (it starts at about 1.9 GB and can grow to 8 GB); boot is not ready yet. |
| Alcatel, Amazon | Firefox OS 1.3, Fire OS 8 update | Real files, kept as plain files. No boot yet. |
| Windows Phone | Windows 10 Mobile 14393 (x86) | Experimental. Reaches the Start screen; very slow without JIT. |
| iPhone | iPhone OS 3.1.3 on a virtual iPhone 3G (S5LBox engine) | Experimental. Downloads Apple's 239 MB firmware or imports your IPSW, then boots to the lock screen. Slow on the interpreter; no audio or network yet. |

## How it works

ePhone does not carry any phone system inside the app. When you create a phone, it downloads the system from its public home, checks the file and unpacks it into a folder on your iPhone. The archive is deleted as soon as it is unpacked, so only the ready-to-run phone stays.

- **Create:** choose a brand and name, then tap Create. A progress bar shows each step.
- **Boot:** a real emulator starts inside the phone body with live screen output, touch and the phone's buttons. The ARM and x86 engines are bundled in the IPA, so Boot works with or without JIT, as often as you like.
- **JIT is optional:** a helper app called StikDebug can prepare faster JIT memory on supported iPhones. Without it, phones run in a slower interpreter and still work.
- **Memory:** ePhone reads your iPhone model and recommends safe RAM values, so iOS is less likely to stop the app when a phone starts.

## Get ePhone

Download the free IPA from the [download page](https://ephone-ios.github.io/ePhone/download/). The current version is 2.2.6, build 68 (64.3 MB), and it needs iOS 15.0 or later.

The IPA is ad-hoc signed, so sign it again with your own Apple ID before you install it. AltStore, SideStore, Sideloadly, Feather or Scarlet all work, or you can use Xcode. TrollStore and LiveContainer also work on supported iOS versions. If you want to try JIT, pick a **development certificate**.

New to ePhone? The [getting started guide](https://ephone-ios.github.io/ePhone/getting-started/) gets you to your first phone. Start with Xubit: it is small and quick.

## Good to know

- **Space:** totals include the ePhone app (about 452 MB installed). Xubit needs about 1.3 GB, Ubuntu Touch 7.2 GB, LuneOS 3.0 GB, BlackBerry 10 5.1 GB, LineageOS 24 4.1 GB, Fire OS 8 2.2 GB, Windows 10 Mobile 6.2 GB and the GSI presets 10.7 to 22.3 GB. ePhone checks free space before the first download and tells you when to make room. The [space table](https://ephone-ios.github.io/ePhone/data/#space) lists every phone and what stays on your iPhone.
- **GSI boot menu:** in the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from `/dev/block/vdc`.
- **Image sources:** ePhone links to images on their public homes or uses a file you supply. The owner's terms still apply, so only use images you are allowed to use. The [images page](https://ephone-ios.github.io/ePhone/images/) lists every source and checksum.
- **No audio and no snapshots.** Phones stop when you leave the emulator screen, because iOS does not let them run in the background.
- **iPhone 3G:** tap the iPhone tile, then **Download iPhone OS** to fetch Apple's 239 MB firmware or **Import IPSW** to pick your own. Setup needs about 1.5 GB free and keeps about 900 MB. The first boot takes a few minutes; the Home, Power, volume and Silent buttons sit below the screen.
- **Storage trouble:** if ePhone is using far more space than expected or a partial download was left behind, delete the phone from the Library first. If the space does not return, delete ePhone, install it again and remove its old data folder. You can also report bugs on GitHub.
- **JIT:** JIT makes emulated phones much faster, roughly 10 to 20 times faster than the interpreter. You can turn it on with AltServer, StikDebug, SideStore or another JIT enabler on a supported iOS version. Without JIT, ePhone falls back to the interpreter, which works but makes the phone sluggish.

## Build from source

The project uses [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate the Xcode project:

```sh
brew install xcodegen
xcodegen generate
open ePhone.xcodeproj
```

The engine and the archive reader also have small tests that run on any computer:

```sh
bash scripts/test-engine.sh
python3 scripts/test_tar_gz.py
```

A build you make yourself has no QEMU engine inside until you add the engine files. The IPA from the download page already includes them, and GitHub Actions rebuilds it when the app changes. To add the engines yourself, see [how the engine loads](https://ephone-ios.github.io/ePhone/core/#loader) and the [build guide](https://ephone-ios.github.io/ePhone/build/).

## Inside the project

ePhone uses [QEMU](https://www.qemu.org/) (built for iOS with [UTM](https://github.com/utmapp/UTM) and Husk) for Android phones, Linux disks and Windows Phone, plus the [S5LBox](https://github.com/j0shua-SYSON/S5LBox) S5L8900 engine for the iPhone tile. QuantumOS, the Xubit system, is also made by this project.

```
ePhone/      the app: screens, phone library, downloader, emulator bridge
Engine/      the S5LBox engine (Engine/s5lbox/) for the iPhone tile and the original test engine
Core/        the QEMU build recipe and adapter
QuantumOS/   the QuantumOS system and its apps
docs/        the documentation site and the IPA download
```

The docs live at <https://ephone-ios.github.io/ePhone/>. Each page is its own folder, so the address ends in a slash instead of `.html`. The root address <https://ephone-ios.github.io/> is a small forwarding page in [ePhone-ios/ephone-ios.github.io](https://github.com/ePhone-ios/ephone-ios.github.io). To edit the docs locally, run `python3 scripts/docs-tool.py index` and `python3 scripts/docs-tool.py check`.

## Credits

ePhone stands on free software from other people: QEMU, UTM, Husk, EDK2, SeaBIOS, UBports, the LineageOS 24 QEMU build by jqssun, OpenHarmony, S5LBox by j0shua-SYSON and more. The full list, with licences, is on the [credits page](https://ephone-ios.github.io/ePhone/credits/).

## License

The QEMU engines and the ePhone adapter are GPL-2.0-or-later. This repository has no separate LICENSE file for the Swift app code yet, so do not assume it is MIT or public domain. See the [credits page](https://ephone-ios.github.io/ePhone/credits/#app-license).
