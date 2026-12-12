//
//  FirmwareInstaller.swift
//  ePhone
//
//  Step 4 of the provisioning pipeline: turns extracted firmware into the
//  virtual disks and boot files QEMU needs, then returns a manifest.
//

import Foundation

enum InstallerError: LocalizedError {
    case noPayloadFound(String)
    case bootImageUnreadable(String)
    case manifestWriteFailed(String)
    case diskCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .noPayloadFound(let detail):
            return "No usable firmware payload was found. \(detail)"
        case .bootImageUnreadable(let detail):
            return "The Android boot image could not be read: \(detail)"
        case .manifestWriteFailed(let detail):
            return "The device manifest was not written: \(detail)"
        case .diskCreationFailed(let detail):
            return "The virtual disk was not created: \(detail)"
        }
    }
}

struct FirmwareInstaller {
    private static let gigabyte: Int64 = 1_073_741_824

    /// Builds all boot assets for the instance and returns its manifest.
    static func install(instance: VirtualPhoneInstance,
                        catalogItem: FirmwareCatalogItem?,
                        directory: URL,
                        extracted: [URL],
                        log: @escaping (String) -> Void) throws -> DeviceManifest {
        try AppPaths.ensureDirectory(directory)

        var allFiles = extracted
        for file in ArchiveExtractor.files(in: directory) where !allFiles.contains(file) {
            allFiles.append(file)
        }

        switch instance.brand {
        case .iphone:
            return try installIPSW(instance: instance,
                                   catalogItem: catalogItem,
                                   directory: directory,
                                   files: allFiles,
                                   log: log)
        case .windowsPhone:
            return try installWindowsPhone(instance: instance,
                                           catalogItem: catalogItem,
                                           directory: directory,
                                           files: allFiles,
                                           log: log)
        case .linux:
            return try installLinux(instance: instance,
                                    catalogItem: catalogItem,
                                    directory: directory,
                                    files: allFiles,
                                    log: log)
        case .android, .xiaomi, .samsung, .huawei, .amazon:
            return try installAndroid(instance: instance,
                                      catalogItem: catalogItem,
                                      directory: directory,
                                      files: allFiles,
                                      log: log)
        }
    }

    // MARK: - Android / HyperOS / One UI / Fire OS / OpenHarmony

    private static func installAndroid(instance: VirtualPhoneInstance,
                                       catalogItem: FirmwareCatalogItem?,
                                       directory: URL,
                                       files: [URL],
                                       log: (String) -> Void) throws -> DeviceManifest {
        let payloadExtensions = ["img", "bin", "raw", "iso"]
        guard let payload = largest(files,
                                    extensions: payloadExtensions,
                                    excludingNames: ["boot.img", "kernel", "ramdisk.img"]) else {
            throw InstallerError.noPayloadFound("The archive does not contain an .img or .bin system image.")
        }
        log("System payload: \(payload.lastPathComponent)")

        let systemDestination = directory.appendingPathComponent("system.img")
        if payload.standardizedFileURL != systemDestination.standardizedFileURL {
            if FileManager.default.fileExists(atPath: systemDestination.path) {
                try FileManager.default.removeItem(at: systemDestination)
            }
            try FileManager.default.copyItem(at: payload, to: systemDestination)
            log("Copied the system image to system.img")
            try? FileManager.default.removeItem(at: payload)
        }

        if AndroidSparseImage.isSparse(systemDestination) {
            log("The system image is sparse. Converting it to raw...")
            let rawTemporary = directory.appendingPathComponent("system-raw.img")
            try AndroidSparseImage.convert(systemDestination, to: rawTemporary)
            try FileManager.default.removeItem(at: systemDestination)
            try FileManager.default.moveItem(at: rawTemporary, to: systemDestination)
            log("Sparse image converted to raw.")
        }

        var kernelName: String?
        var ramdiskName: String?
        var bootArguments: String?

        if let bootImageURL = files.first(where: {
            $0.lastPathComponent.lowercased().contains("boot") && $0.pathExtension.lowercased() == "img"
        }), let bootImage = try? AndroidBootImage.parse(contentsOf: bootImageURL) {
            let kernelURL = directory.appendingPathComponent("kernel")
            let ramdiskURL = directory.appendingPathComponent("ramdisk.img")
            try bootImage.kernel.write(to: kernelURL, options: .atomic)
            if !bootImage.ramdisk.isEmpty {
                try bootImage.ramdisk.write(to: ramdiskURL, options: .atomic)
                ramdiskName = "ramdisk.img"
            }
            kernelName = "kernel"
            bootArguments = bootImage.commandLine
            log("Extracted kernel and ramdisk from \(bootImageURL.lastPathComponent).")
        } else {
            if let kernel = files.first(where: {
                let name = $0.lastPathComponent.lowercased()
                return name == "kernel" || name.hasPrefix("kernel") || name == "image.gz" || name == "image"
            }) {
                let destination = directory.appendingPathComponent("kernel")
                if kernel.standardizedFileURL != destination.standardizedFileURL {
                    try? FileManager.default.copyItem(at: kernel, to: destination)
                }
                kernelName = "kernel"
                log("Using the kernel file from the archive.")
            }
            if let ramdisk = files.first(where: {
                let name = $0.lastPathComponent.lowercased()
                return name == "ramdisk.img" || name.hasPrefix("ramdisk") || name == "initrd.img"
            }) {
                let destination = directory.appendingPathComponent("ramdisk.img")
                if ramdisk.standardizedFileURL != destination.standardizedFileURL {
                    try? FileManager.default.copyItem(at: ramdisk, to: destination)
                }
                ramdiskName = "ramdisk.img"
                log("Using the ramdisk from the archive.")
            }
        }

        let userDataURL = directory.appendingPathComponent("userdata.qcow2")
        let userDataSize = Int64(max(instance.storageGB, 2)) * gigabyte
        try DiskImageFactory.createQCOW2Disk(at: userDataURL, virtualSizeBytes: userDataSize)
        log("Created userdata.qcow2 (\(instance.storageGB) GB virtual).")

        var notes: [String] = []
        if kernelName == nil {
            notes.append("No boot.img, kernel or ramdisk was found. QEMU boots the disk directly; add a Treble boot image for the full Android boot chain.")
        }
        if bootArguments == nil {
            bootArguments = "console=ttyAMA0 androidboot.hardware=ranchu androidboot.selinux=permissive"
        }

        let manifest = DeviceManifest(primaryDisk: "system.img",
                                      userDataDisk: "userdata.qcow2",
                                      snapshotDisk: "userdata.qcow2",
                                      kernel: kernelName,
                                      ramdisk: ramdiskName,
                                      bios: nil,
                                      bootArguments: bootArguments,
                                      machine: instance.brand.qemuMachine,
                                      cpu: instance.brand.architecture.defaultCPU,
                                      extraQEMUArgs: catalogItem?.qemuArgs ?? [],
                                      displayWidth: Int(instance.brand.defaultDisplaySize.width),
                                      displayHeight: Int(instance.brand.defaultDisplaySize.height),
                                      notes: notes,
                                      installedAt: Date())
        return manifest
    }

    // MARK: - Linux

    private static func installLinux(instance: VirtualPhoneInstance,
                                     catalogItem: FirmwareCatalogItem?,
                                     directory: URL,
                                     files: [URL],
                                     log: (String) -> Void) throws -> DeviceManifest {
        guard let payload = largest(files,
                                    extensions: ["qcow2", "img", "raw"],
                                    excludingNames: ["userdata.qcow2"]) else {
            throw InstallerError.noPayloadFound("The archive does not contain a .qcow2 or .img Linux disk.")
        }
        log("Linux disk: \(payload.lastPathComponent)")

        let systemDestination = directory.appendingPathComponent("system.qcow2")
        if payload.standardizedFileURL != systemDestination.standardizedFileURL {
            if FileManager.default.fileExists(atPath: systemDestination.path) {
                try FileManager.default.removeItem(at: systemDestination)
            }
            try FileManager.default.copyItem(at: payload, to: systemDestination)
            log("Copied the Linux disk to system.qcow2")
            try? FileManager.default.removeItem(at: payload)
        }

        // UEFI firmware ships inside the app, next to the QEMU core.
        var biosName: String?
        if let firmware = Bundle.main.url(forResource: "edk2-aarch64-code", withExtension: "fd") {
            let destination = directory.appendingPathComponent("edk2-aarch64-code.fd")
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.copyItem(at: firmware, to: destination)
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                biosName = "edk2-aarch64-code.fd"
                log("Attached the UEFI firmware.")
            } else {
                log("The UEFI firmware copy failed.")
            }
        }

        let userDataURL = directory.appendingPathComponent("userdata.qcow2")
        let userDataSize = Int64(max(instance.storageGB, 1)) * gigabyte
        try DiskImageFactory.createQCOW2Disk(at: userDataURL, virtualSizeBytes: userDataSize)
        log("Created userdata.qcow2 (\(instance.storageGB) GB virtual).")

        var notes = ["Debian boots through UEFI. The first boot can take several minutes with the interpreter core."]
        if biosName == nil {
            notes.append("The UEFI firmware is missing. Reinstall the app with the QEMU core.")
        }

        return DeviceManifest(primaryDisk: "system.qcow2",
                              userDataDisk: "userdata.qcow2",
                              snapshotDisk: "userdata.qcow2",
                              kernel: nil,
                              ramdisk: nil,
                              bios: biosName,
                              bootArguments: nil,
                              machine: instance.brand.qemuMachine,
                              cpu: instance.brand.architecture.defaultCPU,
                              extraQEMUArgs: catalogItem?.qemuArgs ?? [],
                              displayWidth: 720,
                              displayHeight: 1280,
                              notes: notes,
                              installedAt: Date())
    }

    // MARK: - iPhone

    private static func installIPSW(instance: VirtualPhoneInstance,
                                    catalogItem: FirmwareCatalogItem?,
                                    directory: URL,
                                    files: [URL],
                                    log: (String) -> Void) throws -> DeviceManifest {
        let plan = try buildRestorePlan(directory: directory, files: files, log: log)

        let nandURL = directory.appendingPathComponent("nand.img")
        let nandSize = Int64(max(instance.storageGB, 4)) * gigabyte
        try DiskImageFactory.createSparseRawDisk(at: nandURL, sizeBytes: nandSize)
        log("Created nand.img (\(instance.storageGB) GB sparse NAND).")

        var notes = ["The IPSW restore plan is not a bootable NAND. A real IPSW restore is required before Boot."]
        notes.append(contentsOf: plan.notes)
        if plan.components["LLB"] == nil {
            notes.append("LLB was not found in the IPSW. Check the BuildManifest paths.")
        }
        if plan.rootFilesystemDMG == nil {
            notes.append("The root filesystem DMG was not found in the IPSW.")
        }

        return DeviceManifest(primaryDisk: "nand.img",
                              userDataDisk: nil,
                              snapshotDisk: nil,
                              kernel: nil,
                              ramdisk: nil,
                              bios: nil,
                              bootArguments: nil,
                              machine: "iPhone",
                              cpu: "arm1176",
                              extraQEMUArgs: catalogItem?.qemuArgs ?? [],
                              displayWidth: Int(instance.brand.defaultDisplaySize.width),
                              displayHeight: Int(instance.brand.defaultDisplaySize.height),
                              notes: notes,
                              installedAt: Date())
    }

    /// Parses BuildManifest.plist and records the LLB / iBoot / kernelcache / DMG
    /// paths that the qemu-ios restore initializer consumes.
    private static func buildRestorePlan(directory: URL,
                                         files: [URL],
                                         log: (String) -> Void) throws -> IPSWRestorePlan {
        var notes: [String] = []
        let manifestURL = files.first { $0.lastPathComponent == "BuildManifest.plist" }

        var components: [String: String] = [:]
        var identityName: String?
        var manifestRelativePath: String?

        if let manifestURL = manifestURL {
            manifestRelativePath = relativePath(of: manifestURL, in: directory)
            if let data = try? Data(contentsOf: manifestURL),
               let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                       options: [],
                                                                       format: nil),
               let root = plist as? [String: Any] {
                let identities = root["BuildIdentities"] as? [[String: Any]] ?? []
                let identity = identities.first
                identityName = (identity?["Info"] as? [String: Any])?["ProductBuildVersion"] as? String
                if let identityManifest = identity?["Manifest"] as? [String: Any] {
                    for (key, value) in identityManifest {
                        guard let entry = value as? [String: Any],
                              let info = entry["Info"] as? [String: Any],
                              let path = info["Path"] as? String else {
                            continue
                        }
                        if let file = files.first(where: { $0.lastPathComponent == (path as NSString).lastPathComponent }) {
                            components[key] = relativePath(of: file, in: directory)
                        }
                    }
                    log("Read BuildManifest.plist: \(components.count) components mapped.")
                }
            } else {
                notes.append("BuildManifest.plist is present but could not be decoded.")
            }
        } else {
            notes.append("No BuildManifest.plist in the IPSW.")
        }

        let dmg = largest(files, extensions: ["dmg"], excludingNames: [])
        let plan = IPSWRestorePlan(buildManifest: manifestRelativePath,
                                   identity: identityName,
                                   components: components,
                                   rootFilesystemDMG: dmg.flatMap { relativePath(of: $0, in: directory) },
                                   notes: notes,
                                   generatedAt: Date())

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(plan)
        try data.write(to: directory.appendingPathComponent("restore-plan.json"), options: .atomic)
        log("Wrote restore-plan.json (LLB / iBoot / kernelcache / DMG).")
        return plan
    }

    // MARK: - Windows Phone

    private static func installWindowsPhone(instance: VirtualPhoneInstance,
                                            catalogItem: FirmwareCatalogItem?,
                                            directory: URL,
                                            files: [URL],
                                            log: (String) -> Void) throws -> DeviceManifest {
        guard let payload = largest(files, extensions: ["vhd", "vhdx", "img"], excludingNames: []) else {
            throw InstallerError.noPayloadFound("The archive does not contain a .vhd or .img disk.")
        }

        let isVHDX = payload.pathExtension.lowercased() == "vhdx"
        let osDiskName = isVHDX ? "os.vhdx" : "os.vhd"
        let osDisk = directory.appendingPathComponent(osDiskName)
        if payload.standardizedFileURL != osDisk.standardizedFileURL {
            if FileManager.default.fileExists(atPath: osDisk.path) {
                try FileManager.default.removeItem(at: osDisk)
            }
            try FileManager.default.copyItem(at: payload, to: osDisk)
            try? FileManager.default.removeItem(at: payload)
        }
        log("Attached the Windows Phone disk as \(osDiskName).")

        var biosName: String?
        if let firmware = files.first(where: {
            let name = $0.lastPathComponent.lowercased()
            return name.contains("uefi") || name == "qemu_efi.fd" || $0.pathExtension.lowercased() == "fd"
        }) {
            let destination = directory.appendingPathComponent("uefi.fd")
            if firmware.standardizedFileURL != destination.standardizedFileURL {
                try? FileManager.default.copyItem(at: firmware, to: destination)
            }
            biosName = "uefi.fd"
            log("Attached the UEFI firmware from the imported archive.")
        } else if let firmware = Bundle.main.url(forResource: "edk2-arm-code", withExtension: "fd") {
            let destination = directory.appendingPathComponent("edk2-arm-code.fd")
            if !FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.copyItem(at: firmware, to: destination)
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                biosName = "edk2-arm-code.fd"
                log("Attached the bundled 32-bit ARM UEFI firmware.")
            }
        }

        var notes: [String] = []
        if biosName == nil {
            notes.append("No ARM32 UEFI firmware was found. Reinstall the full IPA to restore it.")
        }
        notes.append("Windows Phone needs a bootable 32-bit Windows VHD. ePhone ships the firmware, not the Windows image.")
        notes.append("No Lumia Windows Phone image has been verified with this engine.")

        return DeviceManifest(primaryDisk: osDiskName,
                              userDataDisk: nil,
                              snapshotDisk: nil,
                              kernel: nil,
                              ramdisk: nil,
                              bios: biosName,
                              bootArguments: nil,
                              machine: "virt,highmem=false",
                              cpu: "cortex-a15",
                              extraQEMUArgs: catalogItem?.qemuArgs ?? [],
                              displayWidth: 720,
                              displayHeight: 1280,
                              notes: notes,
                              installedAt: Date())
    }

    // MARK: - Helpers

    private static func largest(_ files: [URL],
                                extensions: [String],
                                excludingNames: [String]) -> URL? {
        files
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .filter { !excludingNames.contains($0.lastPathComponent.lowercased()) }
            .filter { !$0.hasDirectoryPath }
            .sorted { ArchiveExtractor.fileSize($0) > ArchiveExtractor.fileSize($1) }
            .first
    }

    private static func relativePath(of url: URL, in directory: URL) -> String {
        let base = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base) else { return url.lastPathComponent }
        var relative = String(path.dropFirst(base.count))
        while relative.hasPrefix("/") {
            relative.removeFirst()
        }
        return relative
    }
}
