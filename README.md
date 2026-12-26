<p align="center">
  <img src="docs/assets/icon.png" alt="ePhone app icon" width="180" height="180">
</p>

# ePhone — virtual phones on your iPhone

## Universal Smartphone Emulator.

ePhone is a free app for iPhone and iPad that runs virtual phones right on your screen. Pick a brand tile, and ePhone opens its setup screen with a Guest RAM slider and two buttons: Download sets up that brand's phone files, and Import a file… uses a file you already have. ePhone downloads, checks and unpacks the firmware, then puts it inside a phone body. Every tile starts its phone right on your screen. The source is on GitHub.

There are 16 tiles: Xubit, iPhone, Android, Linux, Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix, Huawei, Palm, Alcatel, BlackBerry, Windows Phone and Amazon. Each tile sets up its own phone in one tap, inside its own phone body. The iPhone tile runs real iPhone OS 3.1.3 on a virtual iPhone 3G with the S5LBox engine: tap Download iPhone OS to fetch Apple's firmware, or import your own IPSW.

## What you can run

| Tile | System | What you get |
| --- | --- | --- |
| Xubit | QuantumOS 1.0, this project's own free phone system | Boots in seconds to a home screen with built-in apps. The easiest first try. |
| iPhone | iPhone OS 3.1.3 on a virtual iPhone 3G (S5LBox engine) | Real iPhone OS with touch and the Home, Power, volume and Silent buttons. Downloads Apple's firmware or uses your IPSW. |
| Android (Pixel) | LineageOS 24 | A full Android phone on the ARM engine. |
| Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix | HyperOS 2, One UI 8, OxygenOS 16, ColorOS 16, HiOS 15, XOS 14 (unofficial GSI ports) | Vendor Android interfaces on the LineageOS base, with two quick steps in the boot menu. |
| Huawei | OpenHarmony 7.0 | Huawei's open phone system on the ARM engine. |
| Linux | Ubuntu Touch by UBports, or your own Linux disk | Ubuntu Touch runs on the x86 engine; imported disks use the bundled UEFI firmware. |
| Palm | webOS (LuneOS) | webOS on the x86 engine. |
| BlackBerry | BlackBerry 10 Device Simulator | BlackBerry 10 on the x86 engine. |
| Windows Phone | Windows 10 Mobile 14393 | Windows 10 Mobile on the x86 engine, to the Start screen. |
| Alcatel | Firefox OS 1.3 (stock firmware, Alcatel One Touch Fire) | Boots Firefox OS on the ARM engine. The 114 MB download unpacks to the phone's boot image and system disk, with a Guest RAM slider from 512 MB to 4 GB (2 GB by default). |
| Amazon | Fire OS 8.3.3.8 (Fire HD 10, 13th Gen) | Boots Fire OS on the ARM engine. The 1.4 GB update unpacks to the phone's boot image and system disk, with a Guest RAM slider from 512 MB to 4 GB (2 GB by default). |

## Screenshots

| ePhone Library | Xubit home | Windows 10 Mobile Start | Ubuntu Touch |
| --- | --- | --- | --- |
| <img src="docs/assets/app-library.png" alt="ePhone Library screen with four phones" width="230"> | <img src="docs/assets/quantumos-home.png" alt="Xubit home screen" width="230"> | <img src="docs/assets/windows-10-mobile-start.png" alt="Windows 10 Mobile Start screen" width="230"> | <img src="docs/assets/ubuntu-touch.png" alt="Ubuntu Touch app list" width="230"> |

The ePhone Library picture is a real screenshot of the app, taken from an iOS Simulator run in CI. The Xubit picture is a real capture of the QuantumOS home screen running in QEMU. The Windows 10 Mobile Start screen picture is a real screenshot from a Lumia phone on Windows 10 Mobile (credit: Microsoft, from Wikipedia). The Ubuntu Touch picture is a real screenshot of the Ubuntu Touch 24.04 app list (credit: UltrasonicMadness, Wikimedia Commons, GPL-3.0).

There is also a short [demo animation](https://ephone-ios.github.io/ePhone/#demo) in the docs. It is a drawing (a simulation), not a recording of the app.

## How it works

ePhone does not carry any phone system inside the app. When you create a phone, it downloads the system from its public home, checks the file and unpacks it into a folder on your iPhone. The archive is deleted as soon as it is unpacked, so only the unpacked phone stays.

- **Setup:** tap +, tap a brand tile, set the name and Guest RAM, then tap Download or Import a file…. A progress bar shows each step.
- **Boot:** on every tile, a real emulator starts inside the phone body with live screen output, touch and the phone's buttons. The ARM and x86 engines are bundled in the IPA, so booting works with or without JIT, as often as you like. The S5LBox engine for iPhone OS is bundled too.
- **RAM:** every QEMU tile has a Guest RAM slider in its setup screen and in Settings → RAM tuning. Alcatel and Amazon take 512 MB to 4 GB (2 GB by default); the iPhone 3G keeps a fixed 128 MB.
- **JIT is optional:** a helper app called StikDebug can prepare faster JIT memory on supported iPhones. Without it, phones run in a slower interpreter and still work.
- **Memory:** ePhone reads your iPhone model and recommends safe RAM values, so iOS is less likely to stop the app when a phone starts.
- **Sound:** QEMU phones get a sound card, and ePhone plays the phone's audio on the iPhone speakers while it runs. Sound works when the phone system uses that sound card. Turn it off in Settings → Emulation → Sound. The ring/silent switch mutes it. The iPhone OS 3.1.3 tile and the legacy ARM32 Windows 10 Mobile build have no sound.
- **Clipboard:** the emulator menu has two tools. Paste iPhone clipboard types your iPhone clipboard text into the phone as key presses (QEMU phones, US keyboard, with a text box open in the phone). Copy text from phone screen reads the text on the phone screen with on-device text recognition and copies it to the iPhone clipboard. The menu item is on every phone, including the iPhone tile.
- **Backups and Shared folder:** long press a phone and choose Export backup to save the whole phone as a zip in the Shared folder. Shared shows in the Files app under On My iPhone → ePhone → Shared. Import phone backup… in the Library restores a phone from a zip as a new phone, so the original stays. The backup format uses ZIP64, so it can hold phones over 4 GB.
- **New build notice:** ePhone checks the ePhone source file for a newer build and shows one popup for each new build, with Download and Later buttons. It stays quiet when you are offline.

## Get ePhone

Download the free IPA from the [download page](https://ephone-ios.github.io/ePhone/download/). The current version is 2.2.6, build 73 (63.1 MB), and it needs iOS 15.0 or later. Every build is also on [GitHub Releases](https://github.com/ePhone-ios/ePhone/releases), with the IPA and its SHA-256 attached. For AltStore or SideStore, add the ePhone source: `https://ephone-ios.github.io/ePhone/source.json` (steps on the [install page](https://ephone-ios.github.io/ePhone/installation/#source)).

The IPA is ad-hoc signed, so sign it again with your own Apple ID before you install it. AltStore, SideStore, Sideloadly, Feather or Scarlet all work, or you can use Xcode. TrollStore and LiveContainer also work on supported iOS versions. If you want to try JIT, pick a **development certificate**.

New to ePhone? The [getting started guide](https://ephone-ios.github.io/ePhone/getting-started/) gets you to your first phone. Start with Xubit: it is small and quick.

## Community and support

Join the [ePhone Discord server](https://discord.gg/W5KYmvntRf) for support, bug reports, feature requests and news about new builds. You can also open an issue on [GitHub](https://github.com/ePhone-ios/ePhone/issues).

## Good to know

- **Space:** totals include the ePhone app (about 386 MB installed). Xubit needs about 1.2 GB, Ubuntu Touch 7.1 GB, LuneOS 2.9 GB, BlackBerry 10 5.0 GB, LineageOS 24 4.0 GB, Windows 10 Mobile 6.2 GB and the GSI presets 10.6 to 22.2 GB. ePhone checks free space before the first download and tells you when to make room. The [space table](https://ephone-ios.github.io/ePhone/data/#space) lists every phone, including Alcatel and Amazon, and what stays on your iPhone.
- **GSI boot menu:** in the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from `/dev/block/vdc`.
- **Image sources:** ePhone links to images on their public homes or uses a file you supply. The owner's terms still apply, so only use images you are allowed to use. The [images page](https://ephone-ios.github.io/ePhone/images/) lists every source and checksum.
- **One phone at a time.** Phones stop when you leave the emulator screen, because iOS does not let them run in the background.
- **iPhone 3G:** tap the iPhone tile, then **Download iPhone OS** to fetch Apple's 239 MB firmware or **Import IPSW** to pick your own. Setup needs about 1.5 GB free and keeps about 900 MB. The first boot takes a few minutes; the Home, Power, volume and Silent buttons sit below the screen.
- **Storage trouble:** if ePhone is using far more space than expected or a partial download was left behind, delete the phone from the Library first. If the space does not return, delete ePhone, install it again and remove its old data folder. You can also report bugs on [GitHub](https://github.com/ePhone-ios/ePhone/issues) or in the [Discord server](https://discord.gg/W5KYmvntRf).
- **Full-screen emulation:** turn on **Settings → Emulation → Full-screen emulation** to hide the phone frame and show only the screen, like UTM. A small **Controls** button at the top brings up the emulator controls when you need them. It works for every phone, including the iPhone tile.
- **JIT:** JIT makes emulated phones much faster, roughly 10 to 20 times faster than the interpreter. You can turn it on with AltServer, StikDebug, SideStore or another JIT enabler on a supported iOS version. Without JIT, ePhone uses the interpreter, so give the first boot a little time.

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

A build you make yourself has no QEMU engine inside until you add the engine files. The IPA from the download page already includes them, and GitHub Actions rebuilds it when the app changes and publishes it as a GitHub Release. To add the engines yourself, see [how the engine loads](https://ephone-ios.github.io/ePhone/core/#loader) and the [build guide](https://ephone-ios.github.io/ePhone/build/).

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

ePhone's own code is free software under **GPL-3.0-or-later**: you can use, share and change it under the GNU General Public License, version 3 or any later version. The full text is in [LICENSE](LICENSE). This covers the Swift app, the ARMv6 engine in `Engine/src/`, the build scripts and the docs.

The QEMU engines and the ePhone adapter are GPL-2.0-or-later. Parts from other projects keep their own licenses: `Engine/s5lbox`, SWCompression and BitByteData are MIT. See the [credits page](https://ephone-ios.github.io/ePhone/credits/#app-license).
