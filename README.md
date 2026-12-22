<p align="center">
  <img src="docs/assets/icon.png" alt="ePhone app icon" width="180" height="180">
</p>

# ePhone
## A universal Smartphone Emulator!

ePhone is a free app for iPhone and iPad, with its source on GitHub. It lets
you make virtual smartphones. Pick a brand, tap one button, and ePhone
downloads a real phone system, unpacks it and puts it inside a real-looking
phone body on your screen. You can boot it, touch it, change its memory, copy
it or delete it.

There are 16 tiles to choose from: Compuxter, iPhone, Android, Linux, Xiaomi,
Samsung, OnePlus, OPPO, Tecno, Infinix, Huawei, Palm, Alcatel, BlackBerry,
Windows Phone and Amazon.

The app does not carry any phone system inside it. It downloads each system
from its public home when you make that phone, and it deletes the download
again as soon as it has unpacked. Only the ready-to-run phone stays on your
iPhone.

> **Please read this first:** ePhone is experimental. Some systems boot in a PC
> test, but no phone has finished a boot on a real iPhone yet. It is a fun
> project to try and to build on, not a finished product. The
> [docs](https://ephone-ios.github.io/ePhone/) show the current state of each
> system.

## What can I make?

| Tile | What it runs | Where it stands |
| --- | --- | --- |
| Compuxter | QuantumOS 1.0, ePhone's own small phone system (16 MB) | The easiest to try. Tested in QEMU with its apps |
| iPhone | ePhone's own test engine and a kernel loader | A hardware test, not an iPhone OS boot |
| Android (Pixel) | LineageOS 24 | Experimental |
| Linux | Ubuntu Touch (UBports, PinePhone), plain files | Files only, does not boot yet |
| Xiaomi, Samsung, OnePlus, OPPO, Tecno, Infinix | HyperOS 2, One UI 8, OxygenOS 16, ColorOS 16, HiOS 15, XOS 14 (GSI presets) | Experimental; need the boot menu steps |
| Huawei | OpenHarmony 7.0 preset | Experimental |
| Palm | webOS (LuneOS) | Files only, does not boot yet |
| Alcatel | Firefox OS 1.3 | Files only, does not boot yet |
| BlackBerry | BlackBerry 10 simulator | Files only, does not boot yet |
| Windows Phone | Windows 10 Mobile 14393 (x86) | A PC test reached the Start screen |
| Amazon | Fire OS 8 update (Fire HD 10, 13th Gen), plain file | Files only, does not boot yet |

## How it works

- **Tap create.** ePhone downloads the system with a clear progress bar, checks
  it and unpacks it. The download is deleted as soon as it unpacks.
- **Tap Boot.** A real emulator starts inside the phone body. You get a live
  screen, touch and the phone's keys.
- **The engine is already inside the app.** The download IPA carries the
  emulator for ARM and x86 phones, so Boot works with or without JIT. You can
  boot as many times as you like in one session.
- **JIT is optional.** With a free helper app called StikDebug, phones can run
  faster. Without it, phones run slower but they still run.
- **ePhone looks after memory.** It reads your iPhone model and picks safe
  memory values, so iOS does not stop the app when a phone starts.

## Get ePhone

Download the free IPA from the
[download page](https://ephone-ios.github.io/ePhone/download.html).
The current app version is 2.2.6, build 59. It needs iOS 15.0 or later.

The IPA is ad-hoc signed, so sign it again before you install it. Use
AltStore, SideStore, Sideloadly, Feather or Scarlet with your own Apple ID, or
use Xcode. Pick a **development certificate** if you want to try JIT.
TrollStore and LiveContainer can also install it on supported iOS versions.

New here? The
[getting started guide](https://ephone-ios.github.io/ePhone/getting-started.html)
walks you through your first phone. Start with Compuxter: it is small and quick.

## Good to know

- **Everything is experimental.** Treat each phone as a preview. The
  [troubleshooting page](https://ephone-ios.github.io/ePhone/troubleshooting.html)
  lists common problems and fixes.
- **Free space:** Compuxter needs under 1 GB. Ubuntu Touch needs about 3 GB,
  Fire OS 8 about 2 GB, and Windows 10 Mobile about 6 GB during setup. The GSI
  presets need 11 to 22 GB. ePhone checks the space before it starts and tells
  you if you need to free some.
- **The GSI presets need a few taps in the boot menu.** In the LineageOS menu,
  set SELinux to Permissive and choose Boot GSI from `/dev/block/vdc`.
- **No vendor images are bundled.** ePhone links to images from their public
  sources, or uses a file you supply. The owner's licence still applies. Only
  use images you are allowed to use.
- **The iPhone tile is a test engine**, not a finished iPhone OS. Its button can
  load an Apple kernel file you supply, but the boot stops early.
- **No audio and no snapshots.** Phones stop when you leave the emulator screen,
  because iOS does not allow them to run in the background.

## Build from source

The project uses [XcodeGen](https://github.com/yonaskolb/XcodeGen) to make the
Xcode project.

```sh
brew install xcodegen
xcodegen generate
open ePhone.xcodeproj
```

The engine and the archive reader also have small tests that run on any
computer:

```sh
bash scripts/test-engine.sh
python3 scripts/test_tar_gz.py
```

A build you make yourself has no emulator inside it until you add the engine
files. The IPA from the download page already includes them, and GitHub Actions
builds it again when the app changes. To add the engine files yourself, see
[how the engine loads](https://ephone-ios.github.io/ePhone/core.html#loader)
and the [build guide](https://ephone-ios.github.io/ePhone/build.html).

## Inside the project

ePhone uses [QEMU](https://www.qemu.org/) (built for iOS with
[UTM](https://github.com/utmapp/UTM) and Husk) as its emulator, plus its own
small ARM engine for the iPhone tile. QuantumOS, the Compuxter system, is also
made by this project.

```
ePhone/      the app: screens, phone library, downloader, emulator bridge
Engine/      the small ARM test engine for the iPhone tile
Core/        the QEMU build recipe and adapter
QuantumOS/   the QuantumOS system and its apps
docs/        the documentation site and the IPA download
```

The docs site lives at <https://ephone-ios.github.io/ePhone/>. It has pages on
every brand, the engine, storage, building and fixing problems. To edit the docs
locally, run `python3 scripts/docs-tool.py index` and
`python3 scripts/docs-tool.py check`.

## Credits

ePhone stands on free software from other people: QEMU, UTM, Husk, EDK2,
SeaBIOS, UBports, the LineageOS 24 build by jqssun, OpenHarmony, and
more. The full list, with licences, is on the
[credits page](https://ephone-ios.github.io/ePhone/credits.html).

## License

MIT.
