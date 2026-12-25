//
//  ArchiveExtractor.swift
//  ePhone
//
//  Extracts firmware archives. ZIP is handled natively with a streaming
//  zlib inflate, XZ is handled by SWCompression, plain images are copied.
//

import Foundation
import SWCompression

enum ArchiveError: LocalizedError {
    case unreadableArchive(String)
    case unsupportedArchive(String)
    case corruptArchive(String)
    case unsafePath(String)
    case encryptionUnsupported
    case noSpaceNeeded(requiredBytes: Int64, freeBytes: Int64)
    case noSpace(String)
    case decompressionFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unreadableArchive(let detail):
            return "Cannot read the archive: \(detail)"
        case .unsupportedArchive(let detail):
            return "Unsupported archive: \(detail)"
        case .corruptArchive(let detail):
            return "The archive is damaged: \(detail)"
        case .unsafePath(let path):
            return "The archive contains an unsafe path: \(path)"
        case .encryptionUnsupported:
            return "Encrypted archives are not supported. Use an unencrypted firmware file."
        case .noSpaceNeeded(let required, let free):
            return "Not enough free space. Need \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)), have \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))."
        case .noSpace(let detail):
            return detail
        case .decompressionFailed(let detail):
            return "Decompression failed: \(detail)"
        case .cancelled:
            return "Setup was cancelled."
        }
    }
}

enum ArchiveKind: String {
    case zip
    case xz
    case tarGz
    case tarXz
    case gz
    case raw
}

/// Stateless archive reader used by the provisioning pipeline.
struct ArchiveExtractor {
    /// Detects an archive from its extension and then from its magic bytes.
    static func kind(for url: URL) -> ArchiveKind {
        let extensionName = url.pathExtension.lowercased()
        if ["zip", "ipsw"].contains(extensionName) {
            return .zip
        }
        let lowerName = url.lastPathComponent.lowercased()
        if lowerName.hasSuffix(".tar.xz") || extensionName == "txz" {
            return .tarXz
        }
        if ["xz"].contains(extensionName) {
            return .xz
        }
        if lowerName.hasSuffix(".tar.gz") || extensionName == "tgz" {
            return .tarGz
        }
        if extensionName == "gz" {
            return .gz
        }

        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let header = try? handle.read(upToCount: 6), header.count == 6 {
                let bytes = [UInt8](header)
                if bytes[0] == 0x50, bytes[1] == 0x4B {
                    return .zip
                }
                if bytes[0] == 0xFD, bytes[1] == 0x37, bytes[2] == 0x7A,
                   bytes[3] == 0x58, bytes[4] == 0x5A, bytes[5] == 0x00 {
                    return .xz
                }
                // gzip magic: the only gzip file ePhone accepts is a tar.gz.
                if bytes[0] == 0x1F, bytes[1] == 0x8B {
                    return .tarGz
                }
            }
        }
        return .raw
    }

    /// Extracts `archive` into `directory` and returns the extracted files.
    @discardableResult
    static func extract(archive: URL,
                        to directory: URL,
                        progress: @escaping (Double) -> Void,
                        isCancelled: (() -> Bool)? = nil) throws -> [URL] {
        try AppPaths.ensureDirectory(directory)
        if isCancelled?() == true { throw ArchiveError.cancelled }

        switch kind(for: archive) {
        case .raw:
            return try copyRaw(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        case .zip:
            return try unzip(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        case .xz:
            return try unxz(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        case .tarGz:
            return try untarGz(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        case .tarXz:
            return try untarXz(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        case .gz:
            return try gunzip(archive: archive, to: directory, progress: progress, isCancelled: isCancelled)
        }
    }

    /// Copies a plain image into the device folder in chunks so the progress
    /// bar moves, Cancel is honoured and a full disk gives the free-space
    /// message. A partial copy is always removed.
    private static func copyRaw(archive: URL,
                                to directory: URL,
                                progress: @escaping (Double) -> Void,
                                isCancelled: (() -> Bool)?) throws -> [URL] {
        let destination = directory.appendingPathComponent(archive.lastPathComponent)
        if archive.standardizedFileURL == destination.standardizedFileURL {
            progress(1.0)
            return [destination]
        }
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let sourceSize = fileSize(archive)
        let freeSpace = AppPaths.freeSpaceBytes()
        if sourceSize > 0, freeSpace > 0, sourceSize > freeSpace {
            throw ArchiveError.noSpaceNeeded(requiredBytes: sourceSize, freeBytes: freeSpace)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: nil) else {
            throw ArchiveError.noSpace("The image file could not be written. Free some space and try again.")
        }
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: archive)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw ArchiveError.unreadableArchive(error.localizedDescription)
        }
        defer { try? input.close() }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var copied: Int64 = 0
            let chunkSize = 1_048_576
            progress(0.05)
            while true {
                if isCancelled?() == true { throw ArchiveError.cancelled }
                guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                try output.write(contentsOf: chunk)
                copied += Int64(chunk.count)
                let fraction = sourceSize > 0
                    ? min(0.95, 0.05 + 0.9 * Double(copied) / Double(sourceSize))
                    : 0.95
                progress(fraction)
            }
            try output.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let archiveError = error as? ArchiveError {
                throw archiveError
            }
            throw mapWriteError(error)
        }
        progress(1.0)
        return [destination]
    }

    /// Returns the largest file with one of the expected extensions.
    static func primaryPayload(in files: [URL], preferredExtensions: [String]) -> URL? {
        let preferred = files.filter { preferredExtensions.contains($0.pathExtension.lowercased()) }
        let candidates = preferred.isEmpty ? files : preferred
        return candidates
            .filter { !$0.hasDirectoryPath }
            .sorted { fileSize($0) > fileSize($1) }
            .first
    }

    /// File size in bytes, zero when unavailable.
    static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    /// Recursively lists the files in a folder.
    static func files(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory,
                                                              includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                result.append(url)
            }
        }
        return result
    }

    // MARK: - ZIP

    private struct ZipEntry {
        let name: String
        let method: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let isDirectory: Bool
    }

    private static func unzip(archive: URL,
                              to directory: URL,
                              progress: @escaping (Double) -> Void,
                              isCancelled: (() -> Bool)?) throws -> [URL] {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }

        let fileSize = ArchiveExtractor.fileSize(archive)
        guard fileSize >= 22 else {
            throw ArchiveError.corruptArchive("The ZIP file is too small.")
        }

        let tailLength = Int(min(fileSize, 22 + 65_535))
        let tail = try read(handle: handle, offset: fileSize - Int64(tailLength), length: tailLength)
        guard let eocdIndex = findEndOfCentralDirectory(in: tail) else {
            throw ArchiveError.corruptArchive("The ZIP end record is missing.")
        }

        var entryCount = UInt64(readUInt16(tail, eocdIndex + 10))
        var centralDirectorySize = UInt64(readUInt32(tail, eocdIndex + 12))
        var centralDirectoryOffset = UInt64(readUInt32(tail, eocdIndex + 16))

        var zipPrefix: UInt64 = 0
        let sentinelSize = centralDirectorySize == 0xFFFFFFFF || centralDirectoryOffset == 0xFFFFFFFF
        let locatorOffset = eocdIndex - 20
        let hasZip64Locator = locatorOffset >= 0 && readUInt32(tail, locatorOffset) == 0x07064B50
        // A classic ZIP can have exactly 65,535 entries. Treat that count as
        // ZIP64 only when the ZIP64 locator record is really present.
        let usesZip64 = sentinelSize || (entryCount == 0xFFFF && hasZip64Locator)
        if usesZip64 {
            guard hasZip64Locator else {
                throw ArchiveError.corruptArchive("The ZIP64 locator is missing.")
            }
            let zip64Offset = readUInt64(tail, eocdIndex - 20 + 8)
            guard zip64Offset <= UInt64(Int64.max) else {
                throw ArchiveError.corruptArchive("The ZIP64 end record offset is not valid.")
            }
            let record = try read(handle: handle, offset: Int64(zip64Offset), length: 56)
            guard record.count >= 56, readUInt32(record, 0) == 0x06064B50 else {
                throw ArchiveError.corruptArchive("The ZIP64 end record is damaged.")
            }
            entryCount = readUInt64(record, 32)
            centralDirectorySize = readUInt64(record, 40)
            centralDirectoryOffset = readUInt64(record, 48)
        } else {
            // Some installers (the BlackBerry 10 simulator .bin) are a shell
            // script with a ZIP appended. The central directory offsets then
            // start at the ZIP, not at the file, so add the missing prefix.
            let eocdAbsolute = UInt64(fileSize) - UInt64(tailLength) + UInt64(eocdIndex)
            let (directoryEnd, endOverflow) = centralDirectoryOffset.addingReportingOverflow(centralDirectorySize)
            if !endOverflow && eocdAbsolute > directoryEnd {
                zipPrefix = eocdAbsolute - directoryEnd
            }
        }

        guard centralDirectorySize > 0, centralDirectorySize < 512 * 1024 * 1024 else {
            throw ArchiveError.corruptArchive("The central directory size is not valid.")
        }

        let (patchedOffset, offsetOverflow) = centralDirectoryOffset.addingReportingOverflow(zipPrefix)
        guard !offsetOverflow, patchedOffset <= UInt64(Int64.max) else {
            throw ArchiveError.corruptArchive("The central directory offset is not valid.")
        }
        centralDirectoryOffset = patchedOffset
        let centralDirectory = try read(handle: handle,
                                        offset: Int64(centralDirectoryOffset),
                                        length: Int(centralDirectorySize))

        var entries: [ZipEntry] = []
        var cursor = 0
        var index: UInt64 = 0
        while index < entryCount && cursor + 46 <= centralDirectory.count {
            if isCancelled?() == true { throw ArchiveError.cancelled }
            guard readUInt32(centralDirectory, cursor) == 0x02014B50 else {
                throw ArchiveError.corruptArchive("The central directory entry \(index) is damaged.")
            }

            let flags = readUInt16(centralDirectory, cursor + 8)
            let method = readUInt16(centralDirectory, cursor + 10)
            let crc32 = readUInt32(centralDirectory, cursor + 16)
            var compressedSize = UInt64(readUInt32(centralDirectory, cursor + 20))
            var uncompressedSize = UInt64(readUInt32(centralDirectory, cursor + 24))
            let nameLength = Int(readUInt16(centralDirectory, cursor + 28))
            let extraLength = Int(readUInt16(centralDirectory, cursor + 30))
            let commentLength = Int(readUInt16(centralDirectory, cursor + 32))
            var localOffset = UInt64(readUInt32(centralDirectory, cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let entryEnd = extraStart + extraLength + commentLength
            guard extraStart <= centralDirectory.count, entryEnd <= centralDirectory.count else {
                throw ArchiveError.corruptArchive("The central directory entry \(index) is truncated.")
            }

            let nameData = centralDirectory.subdata(in: nameStart..<extraStart)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? "entry-\(index)"

            // ZIP64 extended information.
            var extraCursor = extraStart
            while extraCursor + 4 <= extraStart + extraLength {
                let fieldID = readUInt16(centralDirectory, extraCursor)
                let fieldSize = Int(readUInt16(centralDirectory, extraCursor + 2))
                var valueCursor = extraCursor + 4
                if fieldID == 0x0001 {
                    if uncompressedSize == 0xFFFFFFFF, valueCursor + 8 <= extraCursor + 4 + fieldSize {
                        uncompressedSize = readUInt64(centralDirectory, valueCursor)
                        valueCursor += 8
                    }
                    if compressedSize == 0xFFFFFFFF, valueCursor + 8 <= extraCursor + 4 + fieldSize {
                        compressedSize = readUInt64(centralDirectory, valueCursor)
                        valueCursor += 8
                    }
                    if localOffset == 0xFFFFFFFF, valueCursor + 8 <= extraCursor + 4 + fieldSize {
                        localOffset = readUInt64(centralDirectory, valueCursor)
                        valueCursor += 8
                    }
                }
                extraCursor += 4 + fieldSize
            }

            if flags & 0x0001 != 0 {
                throw ArchiveError.encryptionUnsupported
            }

            let isDirectory = name.hasSuffix("/") || name.hasSuffix("\\")
            let (entryOffset, offsetOverflow) = localOffset.addingReportingOverflow(zipPrefix)
            guard !offsetOverflow else {
                throw ArchiveError.corruptArchive("The archive entry offset is out of range.")
            }
            entries.append(ZipEntry(name: name,
                                    method: method,
                                    crc32: crc32,
                                    compressedSize: compressedSize,
                                    uncompressedSize: uncompressedSize,
                                    localHeaderOffset: entryOffset,
                                    isDirectory: isDirectory))

            cursor = entryEnd
            index += 1
        }

        guard !entries.isEmpty else {
            throw ArchiveError.corruptArchive("The archive has no entries.")
        }

        let totalBytes = entries.reduce(UInt64(0)) { total, entry in
            entry.isDirectory ? total : saturatingAdd(total, entry.uncompressedSize)
        }
        let freeSpace = AppPaths.freeSpaceBytes()
        if totalBytes > 0 && freeSpace > 0 {
            let required = totalBytes > UInt64(Int64.max) ? Int64.max : Int64(totalBytes)
            if required > freeSpace {
                throw ArchiveError.noSpaceNeeded(requiredBytes: required, freeBytes: freeSpace)
            }
        }

        var extracted: [URL] = []
        var completedBytes: UInt64 = 0
        let totalForProgress = max(totalBytes, 1)

        for entry in entries {
            if isCancelled?() == true { throw ArchiveError.cancelled }
            guard let relativePath = try safeRelativePath(entry.name) else { continue }
            let destination = directory.appendingPathComponent(relativePath)

            if entry.isDirectory {
                try AppPaths.ensureDirectory(destination)
                continue
            }

            if relativePath.hasPrefix("__MACOSX/") {
                completedBytes = saturatingAdd(completedBytes, entry.uncompressedSize)
                continue
            }

            try AppPaths.ensureDirectory(destination.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }

            guard entry.localHeaderOffset <= UInt64(Int64.max) else {
                throw ArchiveError.corruptArchive("The local header for \(entry.name) is out of range.")
            }
            let header = try read(handle: handle,
                                  offset: Int64(entry.localHeaderOffset),
                                  length: 30)
            guard header.count == 30, readUInt32(header, 0) == 0x04034B50 else {
                throw ArchiveError.corruptArchive("The local header for \(entry.name) is damaged.")
            }
            let localNameLength = Int(readUInt16(header, 26))
            let localExtraLength = Int(readUInt16(header, 28))
            let (dataOffset, dataOverflow) = entry.localHeaderOffset
                .addingReportingOverflow(30 + UInt64(localNameLength) + UInt64(localExtraLength))
            guard !dataOverflow, dataOffset <= UInt64(Int64.max),
                  entry.compressedSize <= UInt64(Int64.max) else {
                throw ArchiveError.corruptArchive("The data for \(entry.name) is out of range.")
            }

            switch entry.method {
            case 0:
                guard entry.compressedSize == entry.uncompressedSize else {
                    throw ArchiveError.corruptArchive("The stored entry \(entry.name) has a bad size.")
                }
                do {
                    try copyRange(from: handle,
                                  offset: Int64(dataOffset),
                                  length: Int64(entry.compressedSize),
                                  to: destination,
                                  expectedCRC32: entry.crc32,
                                  isCancelled: isCancelled)
                } catch {
                    throw mapWriteError(error)
                }
            case 8:
                try inflateEntry(sourcePath: archive.path,
                                 sourceOffset: dataOffset,
                                 compressedSize: entry.compressedSize,
                                 destinationPath: destination.path,
                                 expectedSize: entry.uncompressedSize,
                                 expectedCRC32: entry.crc32,
                                 isCancelled: isCancelled)
            default:
                throw ArchiveError.unsupportedArchive("ZIP compression method \(entry.method) is not supported.")
            }

            extracted.append(destination)
            completedBytes = saturatingAdd(completedBytes, entry.uncompressedSize > 0 ? entry.uncompressedSize : 1)
            progress(min(1.0, Double(completedBytes) / Double(totalForProgress)))
        }

        progress(1.0)
        return extracted
    }

    /// Extracts one entry whose name ends with `suffix` from a ZIP archive.
    /// The archive may have bytes in front of the ZIP data (the BlackBerry 10
    /// simulator installer is a shell script with a ZIP appended). The entry
    /// is streamed to `destination`; stored and deflated entries are supported.
    static func extractEntry(archive: URL,
                             matchingSuffix suffix: String,
                             to destination: URL,
                             progress: @escaping (Double) -> Void,
                             isCancelled: (() -> Bool)? = nil) throws -> URL {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let fileSize = ArchiveExtractor.fileSize(archive)
        guard fileSize >= 22 else {
            throw ArchiveError.corruptArchive("The ZIP file is too small.")
        }
        let tailLength = Int(min(fileSize, 22 + 65_535))
        let tail = try read(handle: handle, offset: fileSize - Int64(tailLength), length: tailLength)
        guard let eocdIndex = findEndOfCentralDirectory(in: tail) else {
            throw ArchiveError.corruptArchive("The ZIP end record is missing.")
        }
        let entryCount = UInt64(readUInt16(tail, eocdIndex + 10))
        let centralDirectorySize = UInt64(readUInt32(tail, eocdIndex + 12))
        var centralDirectoryOffset = UInt64(readUInt32(tail, eocdIndex + 16))
        guard entryCount != 0xFFFF, entryCount > 0, centralDirectorySize > 0,
              centralDirectorySize < 512 * 1024 * 1024, centralDirectoryOffset != 0xFFFFFFFF else {
            throw ArchiveError.unsupportedArchive("ZIP64 archives cannot be used for this entry.")
        }
        let eocdAbsolute = UInt64(fileSize) - UInt64(tailLength) + UInt64(eocdIndex)
        var zipPrefix: UInt64 = 0
        let (directoryEnd, endOverflow) = centralDirectoryOffset.addingReportingOverflow(centralDirectorySize)
        if !endOverflow && eocdAbsolute > directoryEnd {
            zipPrefix = eocdAbsolute - directoryEnd
        }
        let (patchedOffset, offsetOverflow) = centralDirectoryOffset.addingReportingOverflow(zipPrefix)
        guard !offsetOverflow, patchedOffset <= UInt64(Int64.max) else {
            throw ArchiveError.corruptArchive("The central directory offset is not valid.")
        }
        centralDirectoryOffset = patchedOffset
        let centralDirectory = try read(handle: handle,
                                        offset: Int64(centralDirectoryOffset),
                                        length: Int(centralDirectorySize))
        let wantedSuffix = suffix.lowercased()
        var cursor = 0
        var index: UInt64 = 0
        while index < entryCount && cursor + 46 <= centralDirectory.count {
            if isCancelled?() == true { throw ArchiveError.cancelled }
            guard readUInt32(centralDirectory, cursor) == 0x02014B50 else {
                throw ArchiveError.corruptArchive("The central directory entry \(index) is damaged.")
            }
            let method = readUInt16(centralDirectory, cursor + 10)
            let crc32 = readUInt32(centralDirectory, cursor + 16)
            let compressedSize = UInt64(readUInt32(centralDirectory, cursor + 20))
            let uncompressedSize = UInt64(readUInt32(centralDirectory, cursor + 24))
            let nameLength = Int(readUInt16(centralDirectory, cursor + 28))
            let extraLength = Int(readUInt16(centralDirectory, cursor + 30))
            let commentLength = Int(readUInt16(centralDirectory, cursor + 32))
            let localOffset = UInt64(readUInt32(centralDirectory, cursor + 42))
            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let entryEnd = extraStart + extraLength + commentLength
            guard extraStart <= centralDirectory.count, entryEnd <= centralDirectory.count else {
                throw ArchiveError.corruptArchive("The central directory entry \(index) is truncated.")
            }
            let nameData = centralDirectory.subdata(in: nameStart..<extraStart)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            if name.lowercased().hasSuffix(wantedSuffix) {
                progress(0.05)
                let (headerOffset, headerOverflow) = localOffset.addingReportingOverflow(zipPrefix)
                guard !headerOverflow, headerOffset <= UInt64(Int64.max) else {
                    throw ArchiveError.corruptArchive("The local header for \(name) is out of range.")
                }
                let header = try read(handle: handle, offset: Int64(headerOffset), length: 30)
                guard header.count == 30, readUInt32(header, 0) == 0x04034B50 else {
                    throw ArchiveError.corruptArchive("The local header for \(name) is damaged.")
                }
                let localNameLength = Int(readUInt16(header, 26))
                let localExtraLength = Int(readUInt16(header, 28))
                let (dataOffset, dataOverflow) = headerOffset
                    .addingReportingOverflow(30 + UInt64(localNameLength) + UInt64(localExtraLength))
                guard !dataOverflow, dataOffset <= UInt64(Int64.max),
                      compressedSize <= UInt64(Int64.max) else {
                    throw ArchiveError.corruptArchive("The data for \(name) is out of range.")
                }
                try AppPaths.ensureDirectory(destination.deletingLastPathComponent())
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                switch method {
                case 0:
                    guard compressedSize == uncompressedSize else {
                        throw ArchiveError.corruptArchive("The stored entry \(name) has a bad size.")
                    }
                    do {
                        try copyRange(from: handle,
                                      offset: Int64(dataOffset),
                                      length: Int64(compressedSize),
                                      to: destination,
                                      expectedCRC32: crc32,
                                      isCancelled: isCancelled)
                    } catch {
                        throw mapWriteError(error)
                    }
                case 8:
                    try inflateEntry(sourcePath: archive.path,
                                     sourceOffset: dataOffset,
                                     compressedSize: compressedSize,
                                     destinationPath: destination.path,
                                     expectedSize: uncompressedSize,
                                     expectedCRC32: crc32,
                                     isCancelled: isCancelled)
                default:
                    throw ArchiveError.unsupportedArchive("ZIP compression method \(method) is not supported.")
                }
                progress(1.0)
                return destination
            }
            cursor = entryEnd
            index += 1
        }
        throw ArchiveError.corruptArchive("The archive does not contain \(suffix).")
    }

    private static func inflateEntry(sourcePath: String,
                                     sourceOffset: UInt64,
                                     compressedSize: UInt64,
                                     destinationPath: String,
                                     expectedSize: UInt64,
                                     expectedCRC32: UInt32,
                                     isCancelled: (() -> Bool)? = nil) throws {
        let cancelFlag = isCancelled.map { ExtractionCancelFlag(isCancelled: $0) }
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let written = sourcePath.withCString { source in
            destinationPath.withCString { destination in
                ephone_inflate_raw(source,
                                   sourceOffset,
                                   compressedSize,
                                   destination,
                                   expectedSize,
                                   expectedCRC32,
                                   immutablePointer(cancelFlag?.pointer),
                                   &errorBuffer,
                                   errorBuffer.count)
            }
        }
        if written < 0 {
            try? FileManager.default.removeItem(atPath: destinationPath)
            if cancelFlag?.isSet == true {
                throw ArchiveError.cancelled
            }
            let message = String(cString: errorBuffer)
            throw mapDecoderError(message.isEmpty ? "The DEFLATE stream is damaged." : message)
        }
    }

    /// Maps a message from the C decoders. A full disk gets a clear free-space
    /// error instead of a decompression error.
    private static func mapDecoderError(_ message: String) -> ArchiveError {
        if message.hasPrefix("Not enough free space") {
            return .noSpace(message)
        }
        if message.hasPrefix("The ZIP entry checksum is wrong") {
            return .corruptArchive(message)
        }
        return .decompressionFailed(message)
    }

    /// Maps a Foundation write error. A full disk gets the same clear message.
    private static func mapWriteError(_ error: Error) -> ArchiveError {
        if let archiveError = error as? ArchiveError {
            return archiveError
        }
        let nsError = error as NSError
        let outOfSpace = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC))
        if outOfSpace {
            return .noSpace("Not enough free space to unpack the image. Free some space and try again.")
        }
        return .unreadableArchive(error.localizedDescription)
    }

    private static func saturatingAdd(_ first: UInt64, _ second: UInt64) -> UInt64 {
        let (sum, overflow) = first.addingReportingOverflow(second)
        return overflow ? UInt64.max : sum
    }

    private static func copyRange(from handle: FileHandle,
                                  offset: Int64,
                                  length: Int64,
                                  to destination: URL,
                                  expectedCRC32: UInt32,
                                  isCancelled: (() -> Bool)? = nil) throws {
        guard offset >= 0, length >= 0 else {
            throw ArchiveError.corruptArchive("The archive entry has a bad size or offset.")
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: nil)
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            try handle.seek(toOffset: UInt64(offset))

            var remaining = length
            var crc: UInt32 = 0
            let chunkSize = 1_048_576
            while remaining > 0 {
                if isCancelled?() == true { throw ArchiveError.cancelled }
                let wanted = Int(min(Int64(chunkSize), remaining))
                guard let chunk = try handle.read(upToCount: wanted), !chunk.isEmpty else {
                    throw ArchiveError.corruptArchive("The archive ended early.")
                }
                try output.write(contentsOf: chunk)
                chunk.withUnsafeBytes { raw in
                    crc = ephone_crc32_update(crc, raw.baseAddress, raw.count)
                }
                remaining -= Int64(chunk.count)
            }
            guard crc == expectedCRC32 else {
                throw ArchiveError.corruptArchive("The ZIP entry checksum is wrong.")
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        var fallback: Int?
        var index = data.count - 22
        while index >= 0 {
            if readUInt32(data, index) == 0x06054B50 {
                // Prefer the record whose comment ends exactly at the file end.
                // A comment that contains the signature bytes must not win.
                let commentLength = Int(readUInt16(data, index + 20))
                let end = index + 22 + commentLength
                if end == data.count {
                    return index
                }
                if fallback == nil && end < data.count {
                    fallback = index
                }
            }
            index -= 1
        }
        return fallback
    }

    // MARK: - XZ

    /// Largest compressed XZ archive accepted by the in-memory decoder.
    private static let maxXZCompressedBytes: Int64 = 512_000_000

    /// Largest uncompressed XZ payload the in-memory decoder may produce. A
    /// small XZ file can name a huge output, so the stream index is checked
    /// before the decoder allocates memory for it.
    private static let maxXZUncompressedBytes: Int64 = 1_500_000_000

    private static func rejectIfXZBomb(archive: URL) throws {
        guard let uncompressed = xzUncompressedSize(of: archive),
              uncompressed > maxXZUncompressedBytes else { return }
        let megabytes = uncompressed / 1_000_000
        throw ArchiveError.unsupportedArchive("This XZ archive unpacks to about \(megabytes) MB, which is too large to unpack in memory. Unpack the file on a computer and import the image.")
    }

    /// Reads the uncompressed size from the XZ stream index (footer, then
    /// index records). Returns nil when the footer cannot be parsed, so an
    /// unusual but valid archive still goes to the decoder.
    private static func xzUncompressedSize(of url: URL) -> Int64? {
        let fileSize = ArchiveExtractor.fileSize(url)
        guard fileSize >= 24, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let footerLength = 12
        guard let footer = try? read(handle: handle, offset: fileSize - Int64(footerLength), length: footerLength),
              footer.count == footerLength, footer[10] == 0x59, footer[11] == 0x5A else { return nil }
        let backward = Int64(readUInt32(footer, 4))
        let indexSize = (backward + 1) * 4
        guard indexSize >= 8, indexSize <= 1 << 20, indexSize + Int64(footerLength) <= fileSize else { return nil }
        guard let index = try? read(handle: handle,
                                    offset: fileSize - Int64(footerLength) - indexSize,
                                    length: Int(indexSize)), index.count == Int(indexSize) else { return nil }
        // Index: indicator byte 0x00, record count (VLI), then pairs of
        // unpadded size and uncompressed size (VLI), then padding and CRC32.
        guard index[0] == 0 else { return nil }
        var cursor = 1
        guard let count = readXZVarInt(index, &cursor), count > 0, count <= 1_000_000 else { return nil }
        var total: Int64 = 0
        for _ in 0..<count {
            guard readXZVarInt(index, &cursor) != nil,
                  let uncompressed = readXZVarInt(index, &cursor) else { return nil }
            guard uncompressed <= UInt64(Int64.max) else { return Int64.max }
            let (sum, overflow) = total.addingReportingOverflow(Int64(uncompressed))
            total = overflow ? Int64.max : sum
            if total > maxXZUncompressedBytes { return total }
        }
        return total
    }

    private static func readXZVarInt(_ data: Data, _ offset: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        for _ in 0..<9 {
            guard offset >= 0, offset < data.count else { return nil }
            let byte = data[offset]
            offset += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    /// Presents a C cancellation flag as the read-only pointer the decoders
    /// take.
    private static func immutablePointer(_ pointer: UnsafeMutablePointer<Int32>?) -> UnsafePointer<Int32>? {
        pointer.map { UnsafePointer($0) }
    }

    /// Gives an extensionless unpacked disk a normal image extension by
    /// looking at its first bytes, so installers and pickers recognise it.
    private static func nameUnpackedImage(_ url: URL) -> URL {
        guard url.pathExtension.isEmpty else { return url }
        var isQCOW2 = false
        if let handle = try? FileHandle(forReadingFrom: url) {
            if let magic = try? handle.read(upToCount: 4), magic.count == 4 {
                let bytes = [UInt8](magic)
                isQCOW2 = bytes[0] == 0x51 && bytes[1] == 0x46 && bytes[2] == 0x49 && bytes[3] == 0xFB
            }
            try? handle.close()
        }
        let renamed = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + (isQCOW2 ? ".qcow2" : ".img"))
        if FileManager.default.fileExists(atPath: renamed.path) {
            try? FileManager.default.removeItem(at: renamed)
        }
        do {
            try FileManager.default.moveItem(at: url, to: renamed)
            return renamed
        } catch {
            return url
        }
    }

    private static func unxz(archive: URL,
                             to directory: URL,
                             progress: @escaping (Double) -> Void,
                             isCancelled: (() -> Bool)?) throws -> [URL] {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let compressedSize = ArchiveExtractor.fileSize(archive)
        guard compressedSize > 0, compressedSize < maxXZCompressedBytes else {
            throw ArchiveError.unsupportedArchive("XZ archives larger than 512 MB are not supported in memory. Unpack the file on a computer and import the image.")
        }
        try rejectIfXZBomb(archive: archive)

        progress(0.1)
        let data: Data
        do {
            data = try Data(contentsOf: archive, options: .mappedIfSafe)
        } catch {
            throw ArchiveError.unreadableArchive(error.localizedDescription)
        }

        let output: Data
        do {
            output = try XZArchive.unarchive(archive: data)
        } catch {
            throw ArchiveError.decompressionFailed("\(error)")
        }
        if isCancelled?() == true { throw ArchiveError.cancelled }
        progress(0.5)

        var name = archive.deletingPathExtension().lastPathComponent
        if name.isEmpty || name == archive.lastPathComponent {
            name = "payload.img"
        }
        let destination = directory.appendingPathComponent(name)
        do {
            try output.write(to: destination, options: .atomic)
        } catch {
            throw mapWriteError(error)
        }
        let result = nameUnpackedImage(destination)

        progress(1.0)
        return [result]
    }

    // MARK: - TAR.GZ

    private static func untarGz(archive: URL,
                                to directory: URL,
                                progress: @escaping (Double) -> Void,
                                isCancelled: (() -> Bool)?) throws -> [URL] {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        progress(0.05)
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let cancelFlag = isCancelled.map { ExtractionCancelFlag(isCancelled: $0) }
        let count = archive.path.withCString { source in
            directory.path.withCString { destination in
                ephone_extract_tar_gz(source, destination, immutablePointer(cancelFlag?.pointer), &errorBuffer, errorBuffer.count)
            }
        }
        if count < 0 {
            if cancelFlag?.isSet == true {
                throw ArchiveError.cancelled
            }
            let message = String(cString: errorBuffer)
            throw mapDecoderError(message.isEmpty ? "The tar.gz archive could not be unpacked." : message)
        }
        if isCancelled?() == true { throw ArchiveError.cancelled }
        progress(1.0)
        let archiveURL = archive.standardizedFileURL
        return files(in: directory).filter { $0.standardizedFileURL != archiveURL }
    }

    // MARK: - GZIP (single file)

    /// Decompresses a single gzip file such as the Ubuntu Touch .img.gz disk
    /// image and writes the plain uncompressed file beside it. The C decoder streams
    /// through a fixed 256 KiB buffer, so a multi-gigabyte image never sits in
    /// memory (the old in-memory path needed about 4 GB of RAM for LuneOS).
    private static func gunzip(archive: URL,
                               to directory: URL,
                               progress: @escaping (Double) -> Void,
                               isCancelled: (() -> Bool)?) throws -> [URL] {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        progress(0.05)
        let name = archive.lastPathComponent.lowercased().hasSuffix(".gz")
            ? String(archive.lastPathComponent.dropLast(3))
            : archive.lastPathComponent + ".out"
        let destination = directory.appendingPathComponent(name)
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let cancelFlag = isCancelled.map { ExtractionCancelFlag(isCancelled: $0) }
        let written = archive.path.withCString { source in
            destination.path.withCString { target in
                ephone_gunzip_file(source, target, immutablePointer(cancelFlag?.pointer), &errorBuffer, errorBuffer.count)
            }
        }
        if written < 0 {
            if cancelFlag?.isSet == true {
                throw ArchiveError.cancelled
            }
            let message = String(cString: errorBuffer)
            throw mapDecoderError(message.isEmpty ? "The gzip file is damaged." : message)
        }
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let result = nameUnpackedImage(destination)
        progress(1.0)
        return [result]
    }

    // MARK: - TAR.XZ

    /// Unpacks a POSIX tar.xz (for example the UBports Ubuntu Touch rootfs)
    /// into plain files. XZ is decoded by SWCompression, then the tar stream
    /// is split into normal files. Symlinks and links are skipped so the
    /// result stays plain files that the user can edit.
    private static func untarXz(archive: URL,
                                to directory: URL,
                                progress: @escaping (Double) -> Void,
                                isCancelled: (() -> Bool)?) throws -> [URL] {
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let compressedSize = ArchiveExtractor.fileSize(archive)
        guard compressedSize > 0, compressedSize < maxXZCompressedBytes else {
            throw ArchiveError.unsupportedArchive("tar.xz archives larger than 512 MB are not supported in memory. Unpack the file on a computer and import the files.")
        }
        try rejectIfXZBomb(archive: archive)
        progress(0.1)
        let data: Data
        do {
            data = try Data(contentsOf: archive, options: .mappedIfSafe)
        } catch {
            throw ArchiveError.unreadableArchive(error.localizedDescription)
        }
        let tarData: Data
        do {
            tarData = try XZArchive.unarchive(archive: data)
        } catch {
            throw ArchiveError.decompressionFailed("\(error)")
        }
        if isCancelled?() == true { throw ArchiveError.cancelled }
        let entries: [TarEntry]
        do {
            entries = try TarContainer.open(container: tarData)
        } catch {
            throw ArchiveError.corruptArchive("\(error)")
        }
        progress(0.4)
        var result: [URL] = []
        for entry in entries {
            if isCancelled?() == true { throw ArchiveError.cancelled }
            guard let path = try safeRelativePath(entry.info.name) else { continue }
            let destination = directory.appendingPathComponent(path)
            if entry.info.type == .directory {
                try AppPaths.ensureDirectory(destination)
                continue
            }
            guard let contents = entry.data else { continue }
            try AppPaths.ensureDirectory(destination.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            do {
                try contents.write(to: destination, options: .atomic)
            } catch {
                throw mapWriteError(error)
            }
            result.append(destination)
            if result.count % 500 == 0 {
                progress(min(0.95, 0.4 + Double(result.count) / Double(max(entries.count, 1)) * 0.55))
            }
        }
        progress(1.0)
        return result
    }

    // MARK: - Helpers

    /// Normalises an archive entry path. Returns nil for an entry that names
    /// only the current folder ("." or "./"), so callers skip it. Throws for
    /// parent-folder traversal.
    private static func safeRelativePath(_ name: String) throws -> String? {
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        var components: [String] = []
        for component in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(component)
            if part == ".." {
                throw ArchiveError.unsafePath(name)
            }
            if part == "." || part.isEmpty {
                continue
            }
            components.append(part)
        }
        guard !components.isEmpty else {
            return nil
        }
        return components.joined(separator: "/")
    }

    private static func read(handle: FileHandle, offset: Int64, length: Int) throws -> Data {
        guard length > 0 else { return Data() }
        guard offset >= 0 else {
            throw ArchiveError.corruptArchive("The archive has a bad offset.")
        }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: length), data.count == length else {
            throw ArchiveError.corruptArchive("The file ended at offset \(offset).")
        }
        return data
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer -> UInt16 in
            let value = buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
            return UInt16(littleEndian: value)
        }
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer -> UInt32 in
            let value = buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            return UInt32(littleEndian: value)
        }
    }

    private static func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer -> UInt64 in
            let value = buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            return UInt64(littleEndian: value)
        }
    }
}

/// Sets a C-visible flag when the Swift cancellation check says stop, so a C
/// decoder that is streaming one large entry ends without waiting for the
/// entry to finish.
private final class ExtractionCancelFlag {
    let pointer: UnsafeMutablePointer<Int32>
    private let timer: DispatchSourceTimer
    private let queue: DispatchQueue

    var isSet: Bool {
        pointer.pointee != 0
    }

    init(isCancelled: @escaping () -> Bool) {
        let cancelQueue = DispatchQueue(label: "com.ephone.extract.cancel")
        queue = cancelQueue
        pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        let source = DispatchSource.makeTimerSource(queue: cancelQueue)
        source.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        source.setEventHandler { [pointer] in
            if pointer.pointee == 0 && isCancelled() {
                pointer.pointee = 1
            }
        }
        source.resume()
        timer = source
    }

    deinit {
        timer.setEventHandler {}
        timer.cancel()
        queue.sync {}
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }
}
