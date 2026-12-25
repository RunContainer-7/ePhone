//
//  GSIImporter.swift
//  ePhone
//
//  Attaches a raw ARM64 Generic System Image to a ready LineageOS VM as the
//  third virtio disk. The LineageOS boot menu then offers it on /dev/block/vdc.
//

import Foundation

enum GSIImportError: LocalizedError {
    case notAndroidVM
    case noImageFound
    case imageTooSmall(Int64)
    case copyFailed(String)
    case notEnoughSpace(String)

    var errorDescription: String? {
        switch self {
        case .notAndroidVM:
            return "This phone has no LineageOS VM. Create a Pixel, Galaxy, Redmi, OnePlus, OPPO, Tecno or Infinix phone first."
        case .noImageFound:
            return "No .img system image was found. Unzip the GSI and pick the raw system image."
        case .imageTooSmall(let bytes):
            return "The image is only \(bytes / 1_048_576) MB. A GSI must be a full system image, usually several GB."
        case .copyFailed(let detail):
            return "The system image could not be copied: \(detail)"
        case .notEnoughSpace(let message):
            return message
        }
    }
}

enum GSIImporter {
    /// Fixed name so the manifest and QEMU always agree.
    static let fileName = "gsi.img"
    private static let minimumBytes: Int64 = 200 * 1_048_576

    /// Copies, unpacks and converts the image, then records it in the manifest.
    /// The old image and manifest stay valid until the new disk is complete.
    /// When `isCancelled` returns true the work stops at the next step, the
    /// old image is restored and ArchiveError.cancelled is thrown.
    @discardableResult
    static func attach(from source: URL,
                       to instance: VirtualPhoneInstance,
                       log: (String) -> Void = { _ in },
                       isCancelled: (() -> Bool)? = nil) throws -> String {
        func checkCancelled() throws {
            if isCancelled?() == true { throw ArchiveError.cancelled }
        }
        let directory = instance.directoryURL
        guard var manifest = DeviceManifest.load(from: directory),
              manifest.firmwareVars != nil else {
            throw GSIImportError.notAndroidVM
        }
        try checkCancelled()

        let fileSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let sourceBytes = Int64(fileSize)
        guard sourceBytes > 0 else {
            throw GSIImportError.copyFailed("the file is empty or unreadable.")
        }
        let needed = requiredSpaceBytes(bytes: sourceBytes,
                                        isRawImage: isRawImage(source),
                                        existingImageBytes: existingImageBytes(in: instance))
        if let message = freeSpaceMessage(needed: needed, at: directory) {
            throw GSIImportError.notEnoughSpace(message)
        }
        try checkCancelled()

        let staging = directory.appendingPathComponent("gsi-staging")
        try? FileManager.default.removeItem(at: staging)
        try AppPaths.ensureDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let copy = staging.appendingPathComponent(source.lastPathComponent)
        do {
            // A document picker copy lives in the app's temporary folder.
            // Move it when possible so a 6 GB image is not copied twice.
            try FileManager.default.moveItem(at: source, to: copy)
        } catch {
            do {
                try FileManager.default.copyItem(at: source, to: copy)
            } catch {
                throw GSIImportError.copyFailed(error.localizedDescription)
            }
        }
        log("Received \(source.lastPathComponent).")
        try checkCancelled()

        // Read the magic bytes, not the file name. A redirect or a CDN link
        // can serve a ZIP or XZ file with any extension. ArchiveExtractor
        // sniffs PK and XZ headers when the extension is not zip or xz.
        var image: URL?
        switch ArchiveExtractor.kind(for: copy) {
        case .raw:
            image = copy
        case .zip, .xz, .tarGz, .tarXz, .gz:
            let unpacked = staging.appendingPathComponent("unpacked")
            do {
                _ = try ArchiveExtractor.extract(archive: copy,
                                                 to: unpacked,
                                                 progress: { _ in },
                                                 isCancelled: isCancelled)
            } catch ArchiveError.cancelled {
                throw ArchiveError.cancelled
            } catch {
                throw GSIImportError.copyFailed("the archive did not open. \(error.localizedDescription)")
            }
            try checkCancelled()
            let images = ArchiveExtractor.files(in: unpacked)
                .filter { $0.pathExtension.lowercased() == "img" }
                .sorted { ArchiveExtractor.fileSize($0) > ArchiveExtractor.fileSize($1) }
            image = images.first { $0.lastPathComponent.lowercased() == "system.img" } ?? images.first
            log("Unpacked the archive.")
        }

        guard let image = image else {
            throw GSIImportError.noImageFound
        }

        let temporary = directory.appendingPathComponent("gsi-new.img")
        try? FileManager.default.removeItem(at: temporary)
        // Any failure after this point removes the staged image, so a failed
        // GSI import never leaves gigabytes behind in the phone folder.
        var finished = false
        defer {
            if !finished {
                try? FileManager.default.removeItem(at: temporary)
            }
        }
        try checkCancelled()
        try FileManager.default.moveItem(at: image, to: temporary)

        if AndroidSparseImage.isSparse(temporary) {
            log("The image is sparse. Converting it to raw...")
            let raw = staging.appendingPathComponent("gsi-raw.img")
            do {
                try AndroidSparseImage.convert(temporary, to: raw, isCancelled: isCancelled)
            } catch AndroidImageError.cancelled {
                throw ArchiveError.cancelled
            }
            try checkCancelled()
            try? FileManager.default.removeItem(at: temporary)
            try FileManager.default.moveItem(at: raw, to: temporary)
            log("Sparse image converted to raw.")
        }

        let finalBytes = ArchiveExtractor.fileSize(temporary)
        guard finalBytes > minimumBytes else {
            try? FileManager.default.removeItem(at: temporary)
            throw GSIImportError.imageTooSmall(finalBytes)
        }
        log("System image: \(ByteCountFormatter.string(fromByteCount: finalBytes, countStyle: .file)).")

        let destination = directory.appendingPathComponent(fileName)
        let backup = directory.appendingPathComponent("gsi-old.img")
        try checkCancelled()
        try? FileManager.default.removeItem(at: backup)
        let hadOldImage = FileManager.default.fileExists(atPath: destination.path)
        if hadOldImage {
            do {
                try FileManager.default.moveItem(at: destination, to: backup)
            } catch {
                throw GSIImportError.copyFailed("the old system image could not be set aside. \(error.localizedDescription)")
            }
        }
        // Put the previous image back, so a failed or cancelled import never
        // loses it.
        func restoreOldImage() {
            try? FileManager.default.removeItem(at: destination)
            if hadOldImage {
                try? FileManager.default.moveItem(at: backup, to: destination)
            }
        }
        do {
            try checkCancelled()
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            restoreOldImage()
            if error is ArchiveError { throw error }
            throw GSIImportError.copyFailed(error.localizedDescription)
        }

        manifest.gsiDisk = fileName
        do {
            try checkCancelled()
            try manifest.save(to: directory)
        } catch {
            // Keep the manifest and the disk in agreement: restore the old
            // image when the new manifest could not be written or the import
            // was cancelled before it.
            restoreOldImage()
            if error is ArchiveError { throw error }
            throw GSIImportError.copyFailed("the manifest could not be saved. \(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: backup)
        finished = true
        log("Added the GSI as the third disk (vdc).")
        return fileName
    }

    /// True when the phone already has a GSI attached.
    static func hasImage(in instance: VirtualPhoneInstance) -> Bool {
        guard let manifest = DeviceManifest.load(from: instance.directoryURL),
              let name = manifest.gsiDisk else { return false }
        return FileManager.default.fileExists(atPath:
            instance.directoryURL.appendingPathComponent(name).path)
    }

    /// True when a GSI image is really attached to the phone. The GSI file
    /// must exist on disk, so the RAM editor, Optimise and
    /// GuestResources.resolve all agree when gsi.img was removed.
    static func isGSIPhone(_ instance: VirtualPhoneInstance) -> Bool {
        return hasImage(in: instance)
    }

    /// Free space a GSI import needs for `bytes` of source data. A compressed
    /// archive needs up to three times its size; a raw image needs its own
    /// size plus a 64 MB margin. An existing GSI stays on disk as gsi-old.img
    /// until the new manifest is saved, so its size is added too.
    static func requiredSpaceBytes(bytes: Int64, isRawImage: Bool, existingImageBytes: Int64) -> Int64 {
        let base: Int64
        if isRawImage {
            base = bytes > Int64.max - 64 * 1_048_576 ? Int64.max : bytes + 64 * 1_048_576
        } else {
            base = bytes > Int64.max / 3 ? Int64.max : bytes * 3
        }
        guard existingImageBytes > 0 else { return base }
        return base > Int64.max - existingImageBytes ? Int64.max : base + existingImageBytes
    }

    /// True when the source is a plain disk image, not an archive. A remote
    /// link cannot be sniffed, so only .img and .raw URLs count as raw there.
    static func isRawImage(_ source: URL) -> Bool {
        if source.isFileURL {
            return ArchiveExtractor.kind(for: source) == .raw
        }
        let ext = source.pathExtension.lowercased()
        return ext == "img" || ext == "raw"
    }

    /// Size of the GSI already attached to the phone, or zero.
    static func existingImageBytes(in instance: VirtualPhoneInstance) -> Int64 {
        let url = instance.directoryURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        return ArchiveExtractor.fileSize(url)
    }

    /// Returns a user message when the volume has less free space than
    /// `needed`. The download path calls this as soon as the server reports a
    /// size, so a large link is stopped before it fills the iPhone.
    static func freeSpaceMessage(needed: Int64, at directory: URL) -> String? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = values?.volumeAvailableCapacityForImportantUsage,
              available > 0, available < needed else {
            return nil
        }
        return "This image needs about \(needed / 1_073_741_824) GB free. Only \(available / 1_073_741_824) GB is free. Free space, or use a smaller GSI."
    }
}
