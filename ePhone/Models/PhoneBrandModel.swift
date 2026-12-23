//
//  PhoneBrandModel.swift
//  ePhone
//
//  Brand catalogue, virtual device model and the firmware download catalogue.
//

import Foundation
import CoreGraphics

// MARK: - Architecture

/// Guest CPU architecture and the QEMU system binary that runs it.
enum PhoneArchitecture: String, Codable, CaseIterable {
    case armQemuIOS = "arm-qemu-ios"
    case aarch64
    case arm32
    /// 32-bit x86 Windows guests. The host library is the x86_64 QEMU target,
    /// which runs both 32-bit and 64-bit x86 guests.
    case x86

    /// QEMU library base name for the QEMU-backed guests. The iPhone row uses
    /// the built-in ePhone engine and never loads a QEMU dylib.
    var qemuBinaryName: String {
        switch self {
        case .aarch64, .arm32:
            return "qemu-system-aarch64"
        case .x86:
            return "qemu-system-x86_64"
        case .armQemuIOS:
            return "ePhone ARMv6"
        }
    }

    /// Default QEMU machine for this architecture.
    var defaultMachine: String {
        switch self {
        case .armQemuIOS:
            return "ePhone"
        case .aarch64, .arm32:
            return "virt"
        case .x86:
            return "q35"
        }
    }

    /// Default guest CPU model.
    var defaultCPU: String {
        switch self {
        case .armQemuIOS:
            return "arm1176"
        case .aarch64:
            return "cortex-a57"
        case .arm32:
            return "cortex-a15"
        case .x86:
            return "core2duo"
        }
    }

    /// Human readable architecture label.
    var displayName: String {
        switch self {
        case .armQemuIOS:
            return "ARMv6 (ePhone engine)"
        case .aarch64:
            return "ARM64"
        case .arm32:
            return "ARM32"
        case .x86:
            return "x86"
        }
    }
}

// MARK: - Firmware format

/// The disk format a brand expects.
enum FirmwareFormat: String, Codable, CaseIterable {
    case ipsw
    case img
    case bin
    case vhd

    var displayName: String {
        rawValue.uppercased()
    }

    /// File types the document picker accepts for this format.
    var acceptedExtensions: [String] {
        switch self {
        case .ipsw:
            return ["ipsw"]
        case .img:
            return ["img", "qcow2", "vmdk", "zip", "xz", "tar", "gz", "tgz"]
        case .bin:
            return ["bin", "img", "vmdk", "zip", "xz"]
        case .vhd:
            return ["vhd", "vhdx", "zip", "xz"]
        }
    }
}

// MARK: - Brand

/// The supported smartphone platforms.
enum PhoneBrand: String, Codable, CaseIterable, Identifiable {
    case quantumOS
    case iphone
    case android
    case linux
    case xiaomi
    case samsung
    case huawei
    case amazon
    case oneplus
    case palm
    case oppo
    case tecno
    case infinix
    case alcatel
    case blackberry
    case windowsPhone

    var id: String { rawValue }

    /// Short name used on badges and cards.
    var displayName: String {
        switch self {
        case .quantumOS: return "Xubit"
        case .iphone: return "iPhone"
        case .android: return "Android"
        case .oneplus: return "OnePlus"
        case .palm: return "Palm"
        case .oppo: return "OPPO"
        case .tecno: return "Tecno"
        case .infinix: return "Infinix"
        case .alcatel: return "Alcatel"
        case .blackberry: return "BlackBerry"
        case .linux: return "Linux"
        case .xiaomi: return "Xiaomi"
        case .samsung: return "Samsung"
        case .huawei: return "Huawei"
        case .amazon: return "Amazon"
        case .windowsPhone: return "Windows Phone"
        }
    }

    /// Platform line shown under the brand name.
    var platformLine: String {
        switch self {
        case .quantumOS: return "QuantumOS 1.0 · experimental"
        case .iphone: return "Platform test · not real iOS"
        case .linux: return "Ubuntu Touch · experimental"
        // Every brand tile shows the real system name, marked experimental.
        // It stays experimental until a boot on a real iPhone is confirmed.
        case .xiaomi: return "HyperOS 2 GSI · experimental"
        case .samsung: return "One UI 8 GSI · experimental"
        case .huawei: return "OpenHarmony 7.0 · experimental"
        case .amazon: return "Fire OS 8 · experimental"
        case .oneplus: return "OxygenOS 16 GSI · experimental"
        case .palm: return "webOS (experimental)"
        case .oppo: return "ColorOS (experimental)"
        case .tecno: return "HiOS (experimental)"
        case .infinix: return "XOS (experimental)"
        case .alcatel: return "Firefox OS (experimental)"
        case .blackberry: return "BlackBerry 10 (experimental)"
        case .android: return "Pixel / LineageOS 24 · experimental"
        case .windowsPhone: return "Windows 10 Mobile · experimental"
        }
    }

    /// Full title in the required "Brand — Platform" form.
    var menuTitle: String {
        "\(displayName) — \(platformLine)"
    }

    var architecture: PhoneArchitecture {
        switch self {
        case .iphone: return .armQemuIOS
        case .android, .linux, .quantumOS, .xiaomi, .samsung, .huawei, .amazon, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return .aarch64
        case .windowsPhone: return .arm32
        }
    }

    /// True when this build can boot the brand with the shipped QEMU core.
    /// The aarch64 core also runs 32-bit ARM guests, so Windows Phone is
    /// available. The iPhone row has no booting core.
    var hasShippedCore: Bool {
        architecture != .armQemuIOS
    }

    /// True for the iPhone tile. Its card opens ePhone's own ARMv6 platform
    /// test. That test is not an iPhone OS boot.
    var opensPlatformTest: Bool {
        self == .iphone
    }

    /// True for the brands that use an Android boot path.
    var isAndroidFamily: Bool {
        switch self {
        case .android, .xiaomi, .samsung, .huawei, .oneplus, .oppo, .tecno, .infinix: return true
        case .iphone, .linux, .quantumOS, .windowsPhone, .palm, .alcatel, .blackberry, .amazon: return false
        }
    }

    /// Why the brand cannot boot in this build, when `hasShippedCore` is false.
    var coreUnavailableReason: String? {
        switch architecture {
        case .aarch64:
            return nil
        case .armQemuIOS:
            return "ePhone's own ARMv6 core runs a platform test and can load a kernelcache, but it cannot finish an iPhone OS boot in this build."
        case .arm32:
            return nil
        case .x86:
            return nil
        }
    }

    var firmwareFormat: FirmwareFormat {
        switch self {
        case .iphone: return .ipsw
        case .android, .linux, .quantumOS, .xiaomi, .samsung, .huawei, .amazon, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return .img
        case .windowsPhone: return .vhd
        }
    }

    var defaultPresetName: String {
        switch self {
        case .quantumOS: return "Xubit / QuantumOS 1.0 (Built-in, experimental)"
        case .iphone: return "ePhone Engine platform test (not real iOS)"
        case .android: return "Pixel / LineageOS 24 (QEMU VM, experimental)"
        case .linux: return "Linux / Ubuntu Touch (x86-64 QEMU image, experimental)"
        case .xiaomi: return "Redmi / HyperOS 2 GSI (one tap setup)"
        case .samsung: return "Galaxy / One UI 8 GSI (one tap setup)"
        case .huawei: return "Mate / OpenHarmony 7.0 (QEMU phone)"
        case .amazon: return "Fire / Fire OS 8 (files only, experimental)"
        case .oneplus: return "OnePlus / OxygenOS 16 GSI (one tap setup)"
        case .palm: return "Palm / LuneOS (webOS, x86-64 emulator, experimental)"
        case .oppo: return "OPPO / ColorOS GSI (one tap setup)"
        case .tecno: return "Tecno / HiOS GSI (one tap setup)"
        case .infinix: return "Infinix / XOS GSI (one tap setup)"
        case .alcatel: return "Alcatel One Touch Fire / Firefox OS (files only, experimental)"
        case .blackberry: return "BlackBerry 10 Simulator (x86 VM, experimental)"
        case .windowsPhone: return "Windows 10 Mobile 14393 (x86, experimental)"
        }
    }

    /// SF Symbol used for the brand tile.
    var symbolName: String {
        switch self {
        case .quantumOS: return "atom"
        case .iphone: return "iphone.homebutton"
        case .android: return "circle.grid.2x2.fill"
        case .linux: return "phone.fill"
        case .xiaomi: return "sparkles"
        case .samsung: return "square.stack.3d.up.fill"
        case .huawei: return "globe"
        case .amazon: return "cart.fill"
        case .oneplus: return "plus.circle.fill"
        case .palm: return "hand.raised.fill"
        case .oppo: return "circle.lefthalf.filled"
        case .tecno: return "camera.fill"
        case .infinix: return "bolt.fill"
        case .alcatel: return "flame.fill"
        case .blackberry: return "circle.grid.cross.fill"
        case .windowsPhone: return "rectangle.on.rectangle"
        }
    }

    /// Accent colour as a hex string (kept as text so the model stays UI free).
    var accentHex: String {
        switch self {
        case .quantumOS: return "8B5CF6"
        case .iphone: return "A8B4C4"
        case .android: return "3DDC84"
        case .linux: return "0D597F"
        case .xiaomi: return "FF6900"
        case .samsung: return "4C8DFF"
        case .huawei: return "E63946"
        case .amazon: return "FF9900"
        case .oneplus: return "EB0028"
        case .palm: return "00A8E8"
        case .oppo: return "1E9E4A"
        case .tecno: return "0072CE"
        case .infinix: return "00A651"
        case .alcatel: return "FF6611"
        case .blackberry: return "2A4B8D"
        case .windowsPhone: return "00A4EF"
        }
    }

    /// Wallpaper gradient used behind the device screen.
    var wallpaperTopHex: String {
        switch self {
        case .quantumOS: return "140B3A"
        case .iphone: return "1B2733"
        case .android: return "0B3D2E"
        case .linux: return "062A3A"
        case .xiaomi: return "3A1400"
        case .samsung: return "0E1E3F"
        case .huawei: return "2A0A0E"
        case .amazon: return "2A1B00"
        case .oneplus: return "2A070D"
        case .palm: return "06202E"
        case .oppo: return "072A14"
        case .tecno: return "051A33"
        case .infinix: return "04240F"
        case .alcatel: return "331505"
        case .blackberry: return "0A1428"
        case .windowsPhone: return "00243D"
        }
    }

    var wallpaperBottomHex: String {
        switch self {
        case .quantumOS: return "03020A"
        case .iphone: return "05080C"
        case .android: return "02110C"
        case .linux: return "01070C"
        case .xiaomi: return "100600"
        case .samsung: return "030812"
        case .huawei: return "120306"
        case .amazon: return "120B00"
        case .oneplus: return "0D0204"
        case .palm: return "01070C"
        case .oppo: return "020D06"
        case .tecno: return "020912"
        case .infinix: return "010C05"
        case .alcatel: return "120702"
        case .blackberry: return "03060D"
        case .windowsPhone: return "000B14"
        }
    }

    /// Screen width / height ratio for the bezel.
    var screenAspect: CGFloat {
        switch self {
        case .quantumOS: return 480.0 / 1040.0
        case .iphone: return 2.0 / 3.0
        case .android, .linux, .xiaomi, .samsung, .huawei, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return 9.0 / 19.5
        case .amazon: return 9.0 / 19.0
        case .windowsPhone: return 9.0 / 16.0
        }
    }

    /// Default guest RAM in megabytes.
    var defaultRAMMB: Int {
        switch self {
        case .quantumOS: return 1024
        case .iphone: return 64
        case .linux: return 2048
        case .windowsPhone: return 4096
        case .android, .xiaomi, .samsung, .huawei, .amazon, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return 2048
        }
    }

    /// Default data disk size in gigabytes.
    var defaultStorageGB: Int {
        switch self {
        case .quantumOS: return 1
        case .iphone: return 8
        case .linux: return 8
        case .windowsPhone: return 16
        case .android, .xiaomi, .samsung, .huawei, .amazon, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return 32
        }
    }

    /// Guest display size used before the first frame arrives.
    var defaultDisplaySize: CGSize {
        switch self {
        case .quantumOS: return CGSize(width: 480, height: 1040)
        case .iphone: return CGSize(width: 320, height: 480)
        case .linux: return CGSize(width: 720, height: 1440)
        case .android, .xiaomi, .samsung, .huawei, .oneplus, .palm, .oppo, .tecno, .infinix, .alcatel, .blackberry: return CGSize(width: 1080, height: 2340)
        case .amazon: return CGSize(width: 1080, height: 2280)
        case .windowsPhone: return CGSize(width: 720, height: 1280)
        }
    }

    /// True for the Android-family launchers that show a navigation bar.
    var usesAndroidNavigationBar: Bool {
        switch self {
        case .android, .xiaomi, .samsung, .huawei, .oneplus, .oppo, .tecno, .infinix: return true
        case .iphone, .linux, .quantumOS, .windowsPhone, .palm, .alcatel, .blackberry, .amazon: return false
        }
    }

    /// True when the bar's buttons are drawn by the system inside the screen.
    /// Pixel and Fire OS normally draw their own bar, the other brands use the
    /// floating bar provided by the bezel.
    var drawsOwnNavigationBar: Bool {
        switch self {
        case .android, .amazon: return true
        default: return false
        }
    }

    /// Target QEMU machine for this brand.
    var qemuMachine: String {
        switch self {
        case .iphone: return "iPhone"
        // Windows 10 ARM32 needs highmem off for its PCIe and USB devices.
        case .windowsPhone: return "virt,highmem=false"
        default: return "virt"
        }
    }
}

// MARK: - Instance

/// One created virtual phone.
struct VirtualPhoneInstance: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var brand: PhoneBrand
    var presetName: String
    var ramMB: Int
    var storageGB: Int
    /// Path relative to the app Documents directory, e.g. "ePhones/<uuid>/system.img".
    /// Relative paths survive app updates because the container path changes.
    var diskImagePath: String
    /// Path relative to Documents where QEMU stores snapshots.
    var snapshotPath: String
    var isProvisioned: Bool
    var createdAt: Date

    init(id: UUID = UUID(),
         name: String,
         brand: PhoneBrand,
         presetName: String,
         ramMB: Int,
         storageGB: Int,
         diskImagePath: String,
         snapshotPath: String,
         isProvisioned: Bool = false,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.brand = brand
        self.presetName = presetName
        self.ramMB = ramMB
        self.storageGB = storageGB
        self.diskImagePath = diskImagePath
        self.snapshotPath = snapshotPath
        self.isProvisioned = isProvisioned
        self.createdAt = createdAt
    }

    /// Absolute device folder.
    var directoryURL: URL {
        AppPaths.directory(for: id)
    }

    /// Absolute path of the boot disk.
    var diskURL: URL {
        AppPaths.absoluteURL(for: diskImagePath)
    }

    /// Absolute path of the snapshot container.
    var snapshotURL: URL {
        AppPaths.absoluteURL(for: snapshotPath)
    }

    /// PNG thumbnail written when a snapshot is saved.
    var snapshotThumbnailURL: URL {
        directoryURL.appendingPathComponent("snapshot.png")
    }

    /// JSON manifest with the boot files written by the provisioner.
    var manifestURL: URL {
        directoryURL.appendingPathComponent("manifest.json")
    }

    /// JSON with the restore plan for the iPhone pipeline.
    var restorePlanURL: URL {
        directoryURL.appendingPathComponent("restore-plan.json")
    }

    /// True when the image file exists on disk.
    var hasDiskImage: Bool {
        FileManager.default.fileExists(atPath: diskURL.path)
    }

    /// Short "4 GB / 32 GB" line for cards. It shows the memory the VM really
    /// gets, including the GSI boost when a GSI is attached.
    var resourceSummary: String {
        let manifest = DeviceManifest.load(from: directoryURL)
        if manifest?.guestProfile == "plainfiles" {
            return "plain files · no guest RAM"
        }
        let effective = GuestResources.resolve(for: self, manifest: manifest).ramMB
        let ram: String
        if effective >= 1024 {
            let gb = Double(effective) / 1024.0
            ram = gb == gb.rounded() ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
        } else {
            ram = "\(effective) MB"
        }
        let storage: String
        if manifest?.guestProfile == "quantumos" {
            storage = "512 MB disk"
        } else if manifest?.guestProfile == "openharmony" {
            storage = "6 disks"
        } else if manifest?.guestProfile == "windows-x86" {
            storage = "fixed VHD"
        } else if manifest?.guestProfile == "x86-vm" {
            storage = "VM disk"
        } else if manifest?.gsiDisk != nil {
            storage = "base VM + GSI"
        } else {
            storage = "\(storageGB) GB"
        }
        return "\(ram) RAM · \(storage)"
    }
}

// MARK: - Firmware catalogue

/// How a downloaded payload is packed.
enum FirmwareArchiveType: String, Codable, CaseIterable {
    case zip
    case xz
    case tarGz
    case tarXz
    case gz
    case raw

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .xz: return "XZ"
        case .tarGz: return "TAR.GZ"
        case .tarXz: return "TAR.XZ"
        case .gz: return "GZ"
        case .raw: return "RAW"
        }
    }
}

/// How ePhone may lawfully provide an image.
///
/// `freeHosted` means the project can host the file itself because the image
/// and every part needed to run it are free software. `ownerDownload` means
/// the file comes from the vendor's own server or page and ePhone must not
/// mirror it. `userImport` means the user must supply a file they are licensed
/// to use; the app only reads the local copy.
enum FirmwareAvailability: String, Codable, CaseIterable, Hashable {
    case freeHosted
    case ownerDownload
    case outsideDownload
    case userImport

    var displayName: String {
        switch self {
        case .freeHosted: return "Free image"
        case .ownerDownload: return "Owner download"
        case .outsideDownload: return "Outside source"
        case .userImport: return "Bring your own"
        }
    }

    /// Short label that fits in a preset row.
    var shortLabel: String {
        switch self {
        case .freeHosted: return "FREE"
        case .ownerDownload: return "OWNER"
        case .outsideDownload: return "OUTSIDE"
        case .userImport: return "YOUR FILE"
        }
    }

    var defaultNote: String {
        switch self {
        case .freeHosted:
            return "Hosted by ePhone under a free licence."
        case .ownerDownload:
            return "Downloaded from the owner's server or linked page. Not mirrored by ePhone."
        case .outsideDownload:
            return "Downloaded from an outside archive, not from the owner. ePhone does not mirror the file."
        case .userImport:
            return "Supplied by you. The file stays on this device; ePhone does not redistribute it."
        }
    }
}

/// One extra file that a preset downloads with its main payload.
/// Every extra file is checked against its SHA-256 before use.
struct FirmwareExtraFile: Codable, Hashable {
    var url: String
    var sizeMB: Int
    var sha256: String
    /// File name used for the download and the extracted folder.
    var fileName: String
    /// Sub-folder under the device folder that receives the unpacked files.
    var folder: String
}

/// One downloadable firmware / GSI / IPSW / VHD entry.
struct FirmwareCatalogItem: Identifiable, Codable, Hashable {
    var id: String
    var brand: PhoneBrand
    var title: String
    var version: String
    var downloadURL: String
    var archiveType: FirmwareArchiveType
    var sizeMB: Int
    var qemuArgs: [String]
    /// Optional SHA-256 of the downloaded archive. The provisioner checks it
    /// before extraction when it is present.
    var sha256: String? = nil
    /// How the app may provide this image. The default is conservative.
    var availability: FirmwareAvailability = .ownerDownload
    /// A one-line reason shown next to the image in the rules sheet.
    var availabilityNote: String? = nil
    /// True when the archive is a complete QEMU VM: its own disks, UEFI
    /// variables and kernel. The storage slider cannot resize such an image.
    var shipsOwnDisks: Bool = false
    /// Bytes in whole MB that the payload adds on disk when it is unpacked,
    /// beside its archive. Nil means the archive is the disk or fits a small
    /// margin. A base VM named by `basePresetID` is counted separately.
    var expandedSizeMB: Int? = nil
    /// Guest architecture this preset needs. Nil means the brand default.
    /// The Windows x86 preset and the Linux, Palm and BlackBerry x86 presets
    /// set this to .x86 so the app loads the x86 core.
    var guestArchitecture: PhoneArchitecture? = nil
    /// Optional MD5 of the downloaded file, for an outside copy that publishes
    /// only an MD5 (Internet Archive). Checked when `sha256` is nil.
    var md5: String? = nil
    /// Identifier of a base preset whose archive is installed first. The
    /// one-tap HyperOS preset uses the LineageOS VM as its base and attaches
    /// the HyperOS GSI as the third disk (vdc).
    var basePresetID: String? = nil
    /// Extra files downloaded with the payload and checked against SHA-256.
    var extraFiles: [FirmwareExtraFile] = []
    /// Guest system name for a one-tap GSI preset, e.g. "One UI 8".
    var guestSystem: String? = nil
    /// Sub-folder under the device folder that receives an unpacked payload
    /// (Firefox OS, Fire OS) or a kept installer file (BlackBerry 10).
    /// Empty means the device folder itself.
    var plainFolder: String = ""

    /// Free space the one-tap setup needs, in MB: the payload archive, its
    /// unpacked files, the extra files and the base VM (archive and unpacked
    /// disks) when the preset sits on one, plus a 256 MB margin.
    var setupRequiredMB: Int {
        var total = sizeMB + (expandedSizeMB ?? 0) + 256
        for extra in extraFiles {
            total += extra.sizeMB
        }
        if let base = FirmwareCatalog.item(withID: basePresetID) {
            total += base.sizeMB + (base.expandedSizeMB ?? 0)
        }
        return total
    }

    /// The same requirement in bytes; the provisioner checks against this.
    var setupRequiredBytes: Int64 {
        Int64(setupRequiredMB) * 1_048_576
    }

    /// The requirement in whole GB, rounded up, for the UI and the docs. iOS
    /// Storage shows decimal GB, so this label is never below the check
    /// (16.4 GB is shown as 17 GB, not 16 GB).
    var setupFreeSpaceGB: Int {
        Int((Double(setupRequiredBytes) / 1_000_000_000).rounded(.up))
    }

    /// Note to show, falling back to the policy for this class.
    var resolvedAvailabilityNote: String {
        availabilityNote ?? availability.defaultNote
    }

    /// True when the URL looks like a file the downloader can stream.
    /// Source pages are shown as "Source page" and need a local file or a
    /// direct link from the user. SourceForge file links end in "/download"
    /// and send the real file to the app, so the file name just before
    /// "/download" counts. The SourceForge presets use the download host
    /// directly, so the file streams without the landing page.
    var isDirectFileURL: Bool {
        guard let url = URL(string: downloadURL) else { return false }
        var path = url.path
        if path.lowercased().hasSuffix("/download") {
            path = String(path.dropLast("/download".count))
        }
        let extensionName = (path as NSString).pathExtension.lowercased()
        let known = ["zip", "ipsw", "xz", "img", "bin", "qcow2", "iso", "vhd", "vhdx", "vmdk", "tar", "gz"]
        return known.contains(extensionName)
    }

    /// Human readable size.
    var sizeText: String {
        if sizeMB >= 1024 {
            return String(format: "%.1f GB", Double(sizeMB) / 1024.0)
        }
        return "\(sizeMB) MB"
    }

    /// A stable identifier for the download progress log.
    var displayLabel: String {
        "\(title) · \(version)"
    }
}

/// Built-in catalogue for normal create paths. The iPhone row does not offer
/// an Apple image in this sheet. Entries flag source pages so the UI can ask
/// for a direct file when the vendor does not expose one.
enum FirmwareCatalog {
    /// Xubit is the brand. QuantumOS is its free phone system: its own
    /// custom kernel and shell, built-in apps and a local store. The image
    /// carries its own 512 MB disk, kernel and initramfs and boots directly,
    /// with no UEFI firmware. The SHA-256 and size come from the Build
    /// QuantumOS CI run that booted it in QEMU.
    static let quantumOS = FirmwareCatalogItem(
        id: "quantumos-arm64",
        brand: .quantumOS,
        title: "Xubit / QuantumOS 1.0 (Free phone)",
        version: "QuantumOS 1.0 · ARM64",
        downloadURL: "https://github.com/RunContainer-7/ePhone/releases/download/quantumos-v2/QuantumOS-1.0-arm64.zip",
        archiveType: .zip,
        sizeMB: 16,
        qemuArgs: [],
        sha256: "67fc98ac3e963665481084ad8e074bb55eb32b4a27a7952be7b43a3646befd34",
        availability: .freeHosted,
        availabilityNote: "Xubit's own free phone system, built in the ePhone repository with a custom kernel and the Quantum shell. GPL-3.0-or-later. QuantumOS boots its own kernel directly with no UEFI firmware. CI boots it in QEMU and taps through the built-in apps; an iPhone boot is not observed yet. Offline v1: no network or audio.",
        shipsOwnDisks: true,
        // The ZIP unpacks to Image (about 33 MB), initrd.img (2 MB) and
        // system.img (512 MB), so the free-space check counts 546 MB.
        expandedSizeMB: 546
    )

    // Ubuntu Touch (UBports) is free software, and it is the only Linux
    // preset. UBports publishes a mainline generic amd64 image on its CI: one
    // raw PC disk (5,000,000,000 bytes) with its own kernel, initrd,
    // bootloader and root filesystem. ePhone hosts a gzip-compressed copy of
    // that image on its GitHub release because Ubuntu Touch is free software,
    // so the tile downloads one file, streams it out on the phone and boots
    // it on the x86 core.
    static let ubuntuTouchID = "linux-ubuntutouch-pinephone"
    static let ubuntuTouchRootfsURL = "https://github.com/ePhone-ios/ePhone/releases/download/ubuntu-touch-x86/ubuntu-touch-x86-64.img.gz"
    static let ubuntuTouchRootfsSHA256 = "94cc1991b923cb9323bce1a163c8e476a18bdef7b98806daa08d2adb304c6eb5"
    static let ubuntuTouchSizeMB = 1190
    static let ubuntuTouchExpandedMB = 5000

    static let linuxUbuntuTouch = FirmwareCatalogItem(
        id: ubuntuTouchID,
        brand: .linux,
        title: "Linux / Ubuntu Touch (x86-64 QEMU image, experimental)",
        version: "Ubuntu Touch (UBports) · x86-64 QEMU image · experimental · unproven",
        downloadURL: ubuntuTouchRootfsURL,
        archiveType: .gz,
        sizeMB: ubuntuTouchSizeMB,
        qemuArgs: [],
        sha256: ubuntuTouchRootfsSHA256,
        availability: .freeHosted,
        availabilityNote: "Ubuntu Touch (UBports) x86-64 QEMU image. One tap downloads ePhone's hosted compressed copy of UBports' mainline generic amd64 image (about 1.2 GB, SHA-256 checked), unpacks the 5 GB disk on the phone and boots it on the x86 core with the PC machine, SeaBIOS, an IDE disk, USB input and an e1000 network card. Ubuntu Touch is free software and includes the OpenStore for apps; ePhone hosts the compressed copy for that reason. In a PC QEMU test the image reached the Ubuntu Touch text console and the ubuntu-phablet login prompt; the graphical shell and an iPhone boot have not been seen yet. Experimental and unproven.",
        shipsOwnDisks: true,
        expandedSizeMB: ubuntuTouchExpandedMB,
        guestArchitecture: .x86
    )
    /// A ready LineageOS image for the QEMU virt machine. It brings its own
    /// kernel, both disks and a UEFI variable store, so the tile sets up with
    /// one download. It is a third-party build; ePhone links to it. One free
    /// image serves every Android-family tile. The installer deletes the
    /// archive after it unpacks, so only the unpacked disks stay on the phone.
    static let lineageVMURL = "https://github.com/jqssun/android-lineage-qemu/releases/download/v2026.11.29/UTM-VM-lineage-24.0-20261129-jqssun-virtio_arm64only.zip"
    static let lineageVMSHA256 = "a3f70a6fb2b354fe15a18daeaaeae55617d0436c5e4a1e40b710adf51fcc2480"
    static let lineageVMSizeMB = 1071
    /// The base archive unpacks to the two VM disks and the UEFI variables.
    static let lineageVMExpandedMB = 2128

    static let androidLineageVM = FirmwareCatalogItem(
        id: "android-lineage-qemu-arm64",
        brand: .android,
        title: "Pixel / LineageOS 24 (QEMU VM)",
        version: "LineageOS 24 · Android 17 · ARM64",
        downloadURL: lineageVMURL,
        archiveType: .zip,
        sizeMB: lineageVMSizeMB,
        qemuArgs: [],
        sha256: lineageVMSHA256,
        availability: .ownerDownload,
        availabilityNote: "Built by the jqssun project from LineageOS. Downloaded from its GitHub release; ePhone does not mirror it. No Google apps.",
        shipsOwnDisks: true,
        expandedSizeMB: lineageVMExpandedMB
    )

    // One UI 8 (Android 16, ARM64) is a free community GSI port from Samsung
    // Galaxy Z Flip 6 (b6q, F741B) firmware by Mystic GSI. The SourceForge
    // copy is behind a browser check, so the preset links to a community
    // Internet Archive copy of the same MysticGSI ZIP. One tap downloads the
    // LineageOS 24 VM as the base and attaches One UI as the third disk.
    static let oneUIGSIID = "samsung-oneui-gsi-one-tap"
    static let oneUIGSIURL = "https://archive.org/download/oneui-b-6q-16-f-741-bxxu-2-cyd-7-ab-20250415-mystic-gsi/Oneui-b6q-16-F741BXXU2CYD7-AB-20250415-MysticGSI.zip"
    static let oneUIGSIMD5 = "ba608ca92c6614691566591cec3843b4"
    static let oneUIGSISizeMB = 4285
    /// The ZIP holds one 7.7 GB raw system.img. The base VM is counted
    /// separately by setupRequiredMB.
    static let oneUIGSIExpandedMB = 7918

    static let samsungOneUIGSI = FirmwareCatalogItem(
        id: oneUIGSIID,
        brand: .samsung,
        title: "Galaxy / One UI 8 GSI (one tap setup)",
        version: "One UI 8 · Android 16 · ARM64 · experimental · unproven",
        downloadURL: oneUIGSIURL,
        archiveType: .zip,
        sizeMB: oneUIGSISizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial One UI 8 GSI port from Samsung Galaxy Z Flip 6 (F741B) firmware by Mystic GSI, from a community Internet Archive copy of the MysticGSI ZIP. ePhone links to it and does not host it; Samsung's firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the One UI image as the third disk. Setup needs about 17 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. No One UI boot in ePhone has been seen.",
        shipsOwnDisks: true,
        expandedSizeMB: oneUIGSIExpandedMB,
        md5: oneUIGSIMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "One UI 8"
    )

    // OxygenOS 16 (Android 16, ARM64) is a free community GSI port by Mystic
    // GSI from OnePlus (OP595DL1) firmware. The preset streams the ZIP from
    // SourceForge's download host, checks its MD5, and one tap attaches it to
    // the LineageOS 24 VM as the third disk.
    static let oxygenOSGSIID = "oneplus-oxygenos-gsi"
    static let oxygenOSGSIURL = "https://downloads.sourceforge.net/project/mystic-gsi-updates/Oxygen/Oxygenos-OP595DL1-16-1763388908922-AB-20260104-MysticGSI.zip"
    static let oxygenOSGSISizeMB = 4961
    /// The ZIP holds one 9.5 GB raw system.img. The base VM is counted
    /// separately by setupRequiredMB.
    static let oxygenOSGSIExpandedMB = 9710
    static let oxygenOSGSIMD5 = "08791d2919a9103e72c85f92874f4b94"

    static let oneplusOxygenOSGSI = FirmwareCatalogItem(
        id: oxygenOSGSIID,
        brand: .oneplus,
        title: "OnePlus / OxygenOS 16 GSI (one tap setup)",
        version: "OxygenOS 16 · Android 16 · ARM64 · experimental · unproven",
        downloadURL: oxygenOSGSIURL,
        archiveType: .zip,
        sizeMB: oxygenOSGSISizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial OxygenOS 16 GSI port from OnePlus (OP595DL1) firmware by Mystic GSI, from the project's free SourceForge folder. ePhone checks the MD5 of the 5.0 GB ZIP (one 9.5 GB system.img inside). ePhone links to it and does not host it; OnePlus firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the OxygenOS image as the third disk. Setup needs about 20 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. No OxygenOS boot in ePhone has been seen.",
        shipsOwnDisks: true,
        expandedSizeMB: oxygenOSGSIExpandedMB,
        md5: oxygenOSGSIMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "OxygenOS 16"
    )
    // HyperOS 2.0.3.0 (Android 15, ARM64) is an unofficial GSI port from Xiaomi
    // 12S Ultra (unicorn) firmware by beyondgsi, kept in a community Internet
    // Archive item. It is a raw 6.1 GB image, so one tap also downloads the
    // free LineageOS VM (the base with the kernel and boot menu) and attaches
    // HyperOS as the third disk. ePhone links to it and does not host it.
    static let hyperOSGSIID = "xiaomi-hyperos-gsi"
    static let hyperOSGSIURL = "https://archive.org/download/hyperos-unicorn-15-os-2.0.3.0.-vlecnxm-ab-20261113-beyond-gsi/Hyperos-unicorn-15-OS2.0.3.0.VLECNXM-AB-20261113-BeyondGSI.img"
    static let hyperOSGSIMD5 = "38dcae470365d30b6a1ae1aa161d5a6a"
    static let hyperOSGSISizeMB = 6272

    static let xiaomiHyperOSGSI = FirmwareCatalogItem(
        id: hyperOSGSIID,
        brand: .xiaomi,
        title: "Redmi / HyperOS 2 GSI (one tap setup)",
        version: "HyperOS 2.0.3.0 · Android 15 · ARM64 · experimental",
        downloadURL: hyperOSGSIURL,
        archiveType: .raw,
        sizeMB: hyperOSGSISizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial HyperOS 2 GSI port from Xiaomi 12S Ultra firmware by beyondgsi, from a community Internet Archive item. ePhone links to it and does not host it; Xiaomi's firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the 6.1 GB raw image as the third disk. Setup needs about 11 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. A QEMU boot report exists for a different HyperOS 3 GSI; no HyperOS boot in ePhone has been seen.",
        shipsOwnDisks: true,
        md5: hyperOSGSIMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "HyperOS 2.0.3.0"
    )

    // ColorOS 16 (Android 16, ARM64) is a free community GSI port by Mystic
    // GSI from OPPO/OnePlus ColorOS firmware (OP64DDL1). The preset streams
    // the ZIP from SourceForge's download host, checks its MD5, and also
    // downloads the free LineageOS 24 VM as the base.
    static let oppoColorOSID = "oppo-coloros-gsi"
    static let oppoColorOSURL = "https://downloads.sourceforge.net/project/mystic-gsi-updates/ColorOS/Coloros-OP64DDL1-16-1769698117230-AB-20260315-MysticGSI.zip"
    static let oppoColorOSMD5 = "4b77c93824bc1200d3ad1c11d60522d6"
    static let oppoColorOSSizeMB = 4318
    /// The ZIP holds one 8.3 GB raw system.img. The base VM is counted
    /// separately by setupRequiredMB.
    static let oppoColorOSExpandedMB = 8500

    static let oppoColorOSGSI = FirmwareCatalogItem(
        id: oppoColorOSID,
        brand: .oppo,
        title: "OPPO / ColorOS GSI (one tap setup)",
        version: "ColorOS 16 · Android 16 · ARM64 · experimental · unproven",
        downloadURL: oppoColorOSURL,
        archiveType: .zip,
        sizeMB: oppoColorOSSizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial ColorOS 16 GSI port from OPPO/OnePlus ColorOS firmware (OP64DDL1) by Mystic GSI, from the project's free SourceForge folder. ePhone links to it and does not host it; the vendor's firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the ColorOS image as the third disk. Setup needs about 18 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. No ColorOS boot in ePhone has been seen.",
        shipsOwnDisks: true,
        expandedSizeMB: oppoColorOSExpandedMB,
        md5: oppoColorOSMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "ColorOS 16"
    )

    // HiOS 15 (Android 15, ARM64) for TECNO phones is a free community GSI
    // port from the NOPSGSI project (TECNO CM5 build, December 2026).
    static let tecnoHiOSID = "tecno-hios-gsi"
    static let tecnoHiOSURL = "https://downloads.sourceforge.net/project/nopsgsi/Hios-TECNO-CM5-15-112074-AB-20261211-NOPSGSI.zip"
    static let tecnoHiOSMD5 = "d8b98590b9da7bfb3fa34acd9e1c6995"
    static let tecnoHiOSSizeMB = 6371
    /// One 10.7 GB raw system image inside the ZIP.
    static let tecnoHiOSExpandedMB = 10963

    static let tecnoHiOSGSI = FirmwareCatalogItem(
        id: tecnoHiOSID,
        brand: .tecno,
        title: "Tecno / HiOS GSI (one tap setup)",
        version: "HiOS 15 · Android 15 · ARM64 · experimental · unproven",
        downloadURL: tecnoHiOSURL,
        archiveType: .zip,
        sizeMB: tecnoHiOSSizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial HiOS 15 GSI port for TECNO phones (CM5, build 112074, December 2026) from the free community NOPSGSI project on SourceForge. ePhone links to it and does not host it; the vendor's firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the HiOS image as the third disk. Setup needs about 22 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. No HiOS boot in ePhone has been seen.",
        shipsOwnDisks: true,
        expandedSizeMB: tecnoHiOSExpandedMB,
        md5: tecnoHiOSMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "HiOS 15"
    )

    // XOS 14 (Android 14) for Infinix phones is a free community GSI port
    // from the NOPSGSI project (Infinix X6882 build, November 2026).
    static let infinixXOSID = "infinix-xos-gsi"
    static let infinixXOSURL = "https://downloads.sourceforge.net/project/nopsgsi/xos-Infinix-X6882-14-260116V1721-AB-20261129-nopsgsi.zip"
    static let infinixXOSMD5 = "5e2451501fb0d3b7128f8b13b12bc797"
    static let infinixXOSSizeMB = 5163
    /// One 9.0 GB raw system image inside the ZIP.
    static let infinixXOSExpandedMB = 9233

    static let infinixXOSGSI = FirmwareCatalogItem(
        id: infinixXOSID,
        brand: .infinix,
        title: "Infinix / XOS GSI (one tap setup)",
        version: "XOS 14 · Android 14 · ARM64 · experimental · unproven",
        downloadURL: infinixXOSURL,
        archiveType: .zip,
        sizeMB: infinixXOSSizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "An unofficial XOS 14 GSI port for Infinix phones (X6882, build 260116V1721, November 2026) from the free community NOPSGSI project on SourceForge. ePhone links to it and does not host it; the vendor's firmware terms apply and no open licence is granted. One tap also downloads the free LineageOS 24 VM (1.07 GB) as the base and attaches the XOS image as the third disk. Setup needs about 19 GB free. In the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. No XOS boot in ePhone has been seen.",
        shipsOwnDisks: true,
        expandedSizeMB: infinixXOSExpandedMB,
        md5: infinixXOSMD5,
        basePresetID: "android-lineage-qemu-arm64",
        guestSystem: "XOS 14"
    )

    // LuneOS is the community webOS build from webOS-ports. Its official
    // qemux86-64 emulator ZIP holds one VMware VMDK disk (1.6 GB) that the x86
    // core boots as an IDE disk with the virtio-gpu display. A PC QEMU test
    // reached the LuneOS 1.0 framebuffer login prompt on that display and
    // default-webos.target with the Luna services started; the webOS card UI
    // itself has not been seen yet.
    static let palmLuneOSID = "palm-luneos-pinephone"
    static let palmLuneOSURL = "https://github.com/webOS-ports/luneos-testing/releases/download/20230514-LuneOS-Testing-Builds/luneos-dev-emulator-qemux86-64-20230514.zip"
    static let palmLuneOSSHA256 = "52979f54bfd39be00ffd359088370d64ab837220ec41a6d23cdac7e9a41809a6"
    static let palmLuneOSSizeMB = 548
    static let palmLuneOSExpandedMB = 1607

    static let palmLuneOS = FirmwareCatalogItem(
        id: palmLuneOSID,
        brand: .palm,
        title: "Palm / LuneOS (webOS, x86-64 emulator)",
        version: "webOS (LuneOS) · x86-64 emulator disk · experimental · unproven",
        downloadURL: palmLuneOSURL,
        archiveType: .zip,
        sizeMB: palmLuneOSSizeMB,
        qemuArgs: [],
        sha256: palmLuneOSSHA256,
        availability: .outsideDownload,
        availabilityNote: "LuneOS (the community webOS build from webOS-ports) x86-64 emulator disk, from the project's GitHub release. ePhone checks the SHA-256 and unpacks the 1.6 GB VMDK disk from a 0.55 GB ZIP. The image is free software and nothing is locked. ePhone sets it up for the x86 core with the PC machine, SeaBIOS, an IDE disk, USB input and an e1000 network card, and gives it the virtio-gpu display because the image's own kernel drives it. A PC QEMU test with the same device arguments reached the LuneOS 1.0 framebuffer login prompt (qemux86-64 login:) on the virtio-gpu display and reached default-webos.target with the Luna services started; the webOS card UI and an iPhone boot have not been seen yet. Experimental and unproven.",
        shipsOwnDisks: true,
        expandedSizeMB: palmLuneOSExpandedMB,
        guestArchitecture: .x86
    )

    // Alcatel One Touch Fire: the real Firefox OS 1.3 stock firmware for the
    // Alcatel One Touch Fire (hamachi) from a community Internet Archive copy.
    static let alcatelFirefoxOSID = "alcatel-firefoxos-stock"
    static let alcatelFirefoxOSURL = "https://archive.org/download/images-hamachi-1.3.0.0-venezuela/images-hamachi-20150201-1.3.0.0-stock-venezuela.tar.xz"
    static let alcatelFirefoxOSMD5 = "c53131c02c7b02911ccb58a294e4c744"
    static let alcatelFirefoxOSSizeMB = 114

    static let alcatelFirefoxOS = FirmwareCatalogItem(
        id: alcatelFirefoxOSID,
        brand: .alcatel,
        title: "Alcatel One Touch Fire / Firefox OS (files only, experimental)",
        version: "Firefox OS 1.3 · ARM · stock firmware (hamachi) · experimental · unproven",
        downloadURL: alcatelFirefoxOSURL,
        archiveType: .tarXz,
        sizeMB: alcatelFirefoxOSSizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "The real Firefox OS 1.3 stock firmware for the Alcatel One Touch Fire (hamachi), from a community Internet Archive copy of the 2015 Venezuela stock ROM. ePhone checks the archive MD5 and unpacks it to plain files under firefoxos/ in the device folder. Nothing is wrapped: the system images and files stay editable. No Firefox OS boot in ePhone has been seen: the build targets the phone's ARM hardware, not the QEMU virt board. Experimental and unproven. Mozilla discontinued Firefox OS and the vendor's firmware terms apply.",
        expandedSizeMB: 512,
        md5: alcatelFirefoxOSMD5,
        plainFolder: "firefoxos"
    )

    // BlackBerry 10: BlackBerry's own BlackBerry 10 Device Simulator for Linux
    // (BB10 10.3.1) from a community Internet Archive copy. It is the real
    // BlackBerry 10 OS image released for app testing, not a phone autoloader.
    // The installer is pulled apart on the phone and deleted; only the
    // simulator disk stays under blackberry/.
    static let blackberry10ID = "blackberry-10-simulator"
    static let blackberry10URL = "https://archive.org/download/blackberry10-device-simulator/BlackBerry10Simulator-Installer-BB10_3_1-2576-Linux-201503090030.bin"
    static let blackberry10MD5 = "656be03a81498b498aeb759cc95e05d6"
    static let blackberry10SizeMB = 1108
    // The 1.13 GB simulator ZIP is unpacked from the 1.16 GB installer, then
    // the ZIP unpacks to a 1.93 GB VMware disk (6 extents). Both archives are
    // deleted, so setup counts the installer, the temporary ZIP and the disk.
    static let blackberry10ExpandedMB = 3062

    static let blackberry10Simulator = FirmwareCatalogItem(
        id: blackberry10ID,
        brand: .blackberry,
        title: "BlackBerry / BlackBerry 10 Simulator (x86 VM)",
        version: "BlackBerry 10.3.1 · simulator VM (x86) · experimental · unproven",
        downloadURL: blackberry10URL,
        archiveType: .raw,
        sizeMB: blackberry10SizeMB,
        qemuArgs: [],
        availability: .outsideDownload,
        availabilityNote: "BlackBerry's own BlackBerry 10 Device Simulator for Linux (BB10 10.3.1 build 2576, 2015), the real BlackBerry 10 OS image that BlackBerry released for app testing, from a community Internet Archive copy. ePhone checks the MD5, pulls the simulator ZIP out of the installer, unpacks the VMware VMDK disk under blackberry/ and deletes the 1.13 GB intermediate ZIP and the 1.16 GB installer. A simulator ZIP or .vmdk disk imported on the tile is set up the same way. ePhone sets the VMDK up for the x86 core with the PC machine, SeaBIOS, an IDE disk, USB input and an e1000 network card. The sparse disk starts at about 1.9 GB and can grow to its 8 GB virtual size as BlackBerry 10 writes, so keep free space for it. BlackBerry 10 is discontinued and the vendor's terms apply. No BlackBerry 10 boot has been seen yet, on a PC or on an iPhone. Experimental and unproven.",
        shipsOwnDisks: true,
        expandedSizeMB: blackberry10ExpandedMB,
        guestArchitecture: .x86,
        md5: blackberry10MD5,
        plainFolder: "blackberry"
    )

    // OpenHarmony is the free base of HarmonyOS. The harmony-contrib project
    // publishes a ready arm64 QEMU phone package built from OpenHarmony 7.0.
    // ePhone links to that GitHub release, checks its SHA-256, unpacks the
    // tar.gz and sets up the six disks from the upstream boot profile.
    static let openHarmonyID = "huawei-openharmony-qemu-arm64"
    static let openHarmonyURL = "https://github.com/harmony-contrib/ohos-qemu/releases/download/v20261117/openharmony-qemu-arm64-arm64_virt-phone.tar.gz"
    static let openHarmonySHA256 = "15fc2ce08fd2a8f1fc370de9c6e916f003f8db2e9a5346ddc882be5c74e5664c"

    static let huaweiOpenHarmony = FirmwareCatalogItem(
        id: openHarmonyID,
        brand: .huawei,
        title: "Mate / OpenHarmony 7.0 (QEMU phone)",
        version: "OpenHarmony 7.0 · ARM64 · TCG · experimental · unproven",
        downloadURL: openHarmonyURL,
        archiveType: .tarGz,
        sizeMB: 1006,
        qemuArgs: [],
        sha256: openHarmonySHA256,
        availability: .ownerDownload,
        availabilityNote: "OpenHarmony 7.0 arm64 phone image from the harmony-contrib/ohos-qemu release. ePhone checks the SHA-256 and sets up the upstream six-disk boot recipe with up to 4 cores, never more than the iPhone has. RAM is recommended for this iPhone (up to 4 GB) and can be set from 1 to 4 GB. Upstream warns that TCG can be too slow for a reliable boot and the ePhone core is an interpreter, so no phone boot is claimed yet. The archive is 1.06 GB and needs about 5 GB free to unpack.",
        expandedSizeMB: 2900
    )

    // Fire OS is Amazon's proprietary Android-based system for Fire tablets.
    // Amazon publishes block update files, not a disk image. The Fire HD 10
    // (13th Gen) Fire OS 8.3.3.8 update comes from Amazon's own update bucket;
    // the SHA-256 is from the fireos-archive list. ePhone checks it and keeps
    // the file as a plain file under fireos/. No Fire OS boot in ePhone yet:
    // the community repack (worthdoingbadly/fireos-android-emulator-repack)
    // builds an Android Emulator image that does not boot on QEMU virt.
    static let amazonFireOSID = "amazon-fire-os"
    static let amazonFireOSURL = "https://fireos-tablet-src.s3.us-west-2.amazonaws.com/4amHNOvwW4KDYd5xDz75MnJ9nn/update-Fire_HD10_13th_Gen-RS8338_user_3339_0030132734852.bin"
    static let amazonFireOSSHA256 = "4de7898ce718a11e924f33eb9ba504e59c26d79d86515c457d3ac45c44e79e0e"
    static let amazonFireOSSizeMB = 1396

    static let amazonFireOS = FirmwareCatalogItem(
        id: amazonFireOSID,
        brand: .amazon,
        title: "Fire / Fire OS 8 (files only, experimental)",
        version: "Fire OS 8.3.3.8 · Fire HD 10 · ARM64 · experimental · unproven",
        downloadURL: amazonFireOSURL,
        archiveType: .raw,
        sizeMB: amazonFireOSSizeMB,
        qemuArgs: [],
        sha256: amazonFireOSSHA256,
        availability: .ownerDownload,
        availabilityNote: "Amazon's own Fire OS 8.3.3.8 update file for the Fire HD 10 (13th Gen), the real Fire OS block update (1.4 GB) from Amazon's update server. ePhone checks the SHA-256 and keeps it as a plain file under fireos/ in the phone folder. It is a block update file, not a disk image, so no Fire OS boot in ePhone yet: the community repack worthdoingbadly/fireos-android-emulator-repack builds an Android Emulator image from it, and that image does not boot on ePhone's QEMU virt machine. Amazon's terms apply; ePhone does not host the file. Experimental and unproven.",
        guestSystem: "Fire OS 8.3.3.8",
        plainFolder: "fireos"
    )

    // Windows 10 Mobile build 14393 is the oldest Microsoft phone emulator
    // image with a direct x86 disk. It is x86, so ePhone uses its x86 core.
    // The Internet Archive item is a community ZIP that holds one stored VHD;
    // ePhone links to it and does not host the file.
    static let windowsPhoneX86ID = "windowsphone-10-x86"
    static let windowsPhoneX86URL = "https://archive.org/download/Windows10MobileBuild14393/Windows10MobileBuild14393.zip"
    static let windowsPhoneX86SHA256 = "e0e10ffdec1f0faefa68cd53d23efdaeee407b2c06e828091134477e13c243c0"
    static let windowsPhoneX86SizeMB = 2265
    static let windowsPhoneX86ExpandedMB = 2981

    static let windowsPhoneX86 = FirmwareCatalogItem(
        id: windowsPhoneX86ID,
        brand: .windowsPhone,
        title: "Windows 10 Mobile 14393 (x86, very slow)",
        version: "Windows 10 Mobile 14393 · x86 · experimental",
        downloadURL: windowsPhoneX86URL,
        archiveType: .zip,
        sizeMB: windowsPhoneX86SizeMB,
        qemuArgs: [],
        sha256: windowsPhoneX86SHA256,
        availability: .outsideDownload,
        availabilityNote: "Microsoft's Windows 10 Mobile 14393 x86 emulator disk, from a community Internet Archive ZIP. ePhone links to it and does not host it. The ZIP is about 2.2 GB and holds a 2.9 GB VHD; setup needs about 6 GB free. It runs on the x86 core with software emulation. No iPhone boot has been seen yet, and it is much slower than a PC.",
        shipsOwnDisks: true,
        expandedSizeMB: windowsPhoneX86ExpandedMB,
        guestArchitecture: .x86
    )

    /// Entries offered as normal create paths. The iPhone row does not offer an
    /// Apple image in this sheet.
    static let defaultItems: [FirmwareCatalogItem] = [
        quantumOS,
        androidLineageVM,
        samsungOneUIGSI,
        xiaomiHyperOSGSI,
        huaweiOpenHarmony,
        amazonFireOS,
        oneplusOxygenOSGSI,
        oppoColorOSGSI,
        tecnoHiOSGSI,
        infinixXOSGSI,
        palmLuneOS,
        alcatelFirefoxOS,
        blackberry10Simulator,
        linuxUbuntuTouch,
        windowsPhoneX86
    ]

    /// Every catalogue entry. Kept separate from the create list so a policy
    /// view can show the full set without enabling a boot path.
    static let allItems: [FirmwareCatalogItem] = defaultItems

    /// Entries for one brand.
    static func items(for brand: PhoneBrand) -> [FirmwareCatalogItem] {
        defaultItems.filter { $0.brand == brand }
    }

    /// The entry chosen by default for a brand.
    static func defaultItem(for brand: PhoneBrand) -> FirmwareCatalogItem? {
        items(for: brand).first
    }

    /// Lookup by identifier.
    static func item(withID id: String?) -> FirmwareCatalogItem? {
        guard let id = id else { return nil }
        return defaultItems.first { $0.id == id }
    }
}
