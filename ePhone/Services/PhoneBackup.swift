//
//  PhoneBackup.swift
//  ePhone
//
//  Phone backups as zip files in the Shared folder.
//
//  Export writes a streaming ZIP archive (stored entries, CRC-32 computed
//  while writing, ZIP64 headers when a file or the archive passes 4 GB) so a
//  phone folder of any size is saved without loading it into memory.
//
//  Import unpacks a backup with the app's ZIP extractor (stored and deflated
//  entries, CRC-32 checked, ZIP64 supported) into a hidden staging folder,
//  gives the phone a new id and name, and moves it into the library. The
//  original phone stays untouched.
//

import Foundation

enum PhoneBackupError: LocalizedError {
    case cancelled
    case notABackup
    case missingPhoneFolder
    case noSpace(requiredBytes: Int64, freeBytes: Int64)
    case writeFailed(String)
    case damagedBackup(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "The backup was cancelled."
        case .notABackup:
            return "This zip is not an ePhone backup. An ePhone backup has instance.json at the top level."
        case .missingPhoneFolder:
            return "The phone folder is missing."
        case .noSpace(let required, let free):
            let freeText = ByteCountFormatter.string(fromByteCount: max(0, free), countStyle: .file)
            if required > 0 {
                let requiredText = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                return "Not enough free space. Need \(requiredText), have \(freeText)."
            }
            return "Not enough free space. Free some space (this iPhone has \(freeText)) and try again."
        case .writeFailed(let detail):
            return "The backup could not be written: \(detail)"
        case .damagedBackup(let detail):
            return detail
        }
    }
}

enum PhoneBackup {

    /// Entry inside the zip: its path relative to the phone folder.
    fileprivate struct BackupEntry {
        let relativePath: String
        let url: URL
        let isDirectory: Bool
        let size: UInt64
        let modified: Date
    }

    /// One central directory record of the archive being written.
    fileprivate struct CentralRecord {
        let name: Data
        let flags: UInt16
        let method: UInt16
        let dosTime: UInt16
        let dosDate: UInt16
        let crc: UInt32
        let size: UInt64
        let localOffset: UInt64
        let isDirectory: Bool
    }

    // MARK: - Export

    /// Zips the phone folder into `folder` and returns the new zip file.
    /// The archive is written to a `.part` file first and renamed at the end,
    /// so a cancelled or failed export never leaves a half zip behind.
    @discardableResult
    static func export(instance: VirtualPhoneInstance,
                       toFolder folder: URL,
                       version: String,
                       build: String,
                       progress: @escaping (Double) -> Void,
                       isCancelled: () -> Bool) throws -> URL {
        let fileManager = FileManager.default
        let source = instance.directoryURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PhoneBackupError.missingPhoneFolder
        }
        try AppPaths.ensureDirectory(folder)

        var entries = collectEntries(in: source, isCancelled: isCancelled)
        guard !entries.isEmpty else {
            throw PhoneBackupError.missingPhoneFolder
        }
        // Put instance.json first so other tools see the phone name at once.
        entries.sort { first, second in
            if first.relativePath == second.relativePath { return false }
            if first.relativePath == "instance.json" { return true }
            if second.relativePath == "instance.json" { return false }
            return first.relativePath < second.relativePath
        }

        let totalBytes = entries.reduce(UInt64(0)) { total, entry in
            entry.isDirectory ? total : total + entry.size
        }
        let free = AppPaths.freeSpaceBytes()
        if free > 0 {
            // Zip headers and the central directory add a small amount.
            let required = totalBytes + 16 * 1_048_576
            if required > UInt64(min(free, Int64.max)) {
                let requiredForMessage = totalBytes > UInt64(Int64.max) ? Int64.max : Int64(totalBytes)
                throw PhoneBackupError.noSpace(requiredBytes: requiredForMessage, freeBytes: free)
            }
        }

        let baseName = "\(cleanFileName(instance.name))-\(version)-b\(build)"
        let destination = uniqueDestination(folder: folder, baseName: baseName)
        let partURL = folder.appendingPathComponent(destination.lastPathComponent + ".part")
        try? fileManager.removeItem(at: partURL)
        guard fileManager.createFile(atPath: partURL.path, contents: nil, attributes: nil) else {
            throw PhoneBackupError.writeFailed("The file could not be created in the Shared folder.")
        }

        var handle: FileHandle?
        do {
            let output = try FileHandle(forWritingTo: partURL)
            handle = output
            let writer = ZipWriter(handle: output)
            var completed: UInt64 = 0
            let totalForProgress = max(totalBytes, 1)

            for entry in entries {
                if isCancelled() { throw PhoneBackupError.cancelled }
                if entry.isDirectory {
                    try writer.writeDirectory(entry)
                    continue
                }
                try writer.beginFile(entry)
                let input = try FileHandle(forReadingFrom: entry.url)
                defer { try? input.close() }
                var crc: UInt32 = 0
                var written: UInt64 = 0
                let chunkSize = 1_048_576
                while true {
                    if isCancelled() { throw PhoneBackupError.cancelled }
                    guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                    try writer.write(chunk)
                    chunk.withUnsafeBytes { raw in
                        crc = ephone_crc32_update(crc, raw.baseAddress, raw.count)
                    }
                    written += UInt64(chunk.count)
                    completed += UInt64(chunk.count)
                    progress(min(1.0, Double(completed) / Double(totalForProgress)))
                }
                // The size on disk is known from the file attributes. If the
                // file changed size while it was read, the real count wins.
                try writer.endFile(crc: crc, size: written)
            }
            try writer.finishCentralDirectory()
            try output.synchronize()
            try output.close()
            handle = nil

            if isCancelled() { throw PhoneBackupError.cancelled }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: partURL, to: destination)
            progress(1.0)
            return destination
        } catch {
            if let output = handle {
                try? output.close()
            }
            try? fileManager.removeItem(at: partURL)
            throw mapWriteError(error)
        }
    }

    /// Lists every file and folder of a phone folder, skipping hidden entries
    /// (markers such as `.inprogress`) and symlinks.
    private static func collectEntries(in source: URL,
                                       isCancelled: () -> Bool) -> [BackupEntry] {
        let fileManager = FileManager.default
        let rootPath = source.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                      .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fileManager.enumerator(at: source,
                                                      includingPropertiesForKeys: keys,
                                                      options: []) else {
            return []
        }
        var entries: [BackupEntry] = []
        var visited = 0
        for case let url as URL in enumerator {
            if visited % 64 == 0 && isCancelled() { break }
            visited += 1
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            let isDirectory = values?.isDirectory == true
            let hiddenComponent = relative.split(separator: "/").contains { $0.hasPrefix(".") }
            if hiddenComponent {
                if isDirectory { enumerator.skipDescendants() }
                continue
            }
            let modified = values?.contentModificationDate ?? Date()
            if isDirectory {
                entries.append(BackupEntry(relativePath: relative + "/",
                                           url: url,
                                           isDirectory: true,
                                           size: 0,
                                           modified: modified))
            } else if values?.isRegularFile == true {
                entries.append(BackupEntry(relativePath: relative,
                                           url: url,
                                           isDirectory: false,
                                           size: UInt64(max(0, values?.fileSize ?? 0)),
                                           modified: modified))
            }
        }
        return entries
    }

    // MARK: - Import

    /// Unpacks a backup zip into a hidden staging folder, gives it `newID`
    /// and moves it into the phone library. The caller sets the final unique
    /// name (and saves instance.json again) on the main thread. Throws
    /// `PhoneBackupError.notABackup` when the zip has no readable
    /// `instance.json` at its top level.
    static func importBackup(from archive: URL,
                             newID: UUID,
                             progress: @escaping (Double) -> Void,
                             isCancelled: @escaping () -> Bool) throws -> VirtualPhoneInstance {
        let fileManager = FileManager.default
        try AppPaths.ensureDirectory(AppPaths.ephonesRoot)
        let staging = AppPaths.ephonesRoot.appendingPathComponent(".import-\(newID.uuidString)")
        try? fileManager.removeItem(at: staging)
        var moved = false
        defer {
            if !moved {
                try? fileManager.removeItem(at: staging)
            }
        }

        // Refuse a zip without a top-level instance.json before unpacking
        // it, so a large unrelated zip is not written to disk first. The
        // central directory at the end of a zip holds entry names in plain
        // text. The full check below still runs after unpacking.
        if !containsBackupEntry(archive: archive) {
            throw PhoneBackupError.notABackup
        }
        do {
            try ArchiveExtractor.extract(archive: archive,
                                         to: staging,
                                         progress: { value in progress(min(0.95, max(0, value) * 0.95)) },
                                         isCancelled: isCancelled)
        } catch let error as ArchiveError {
            if case .cancelled = error {
                throw PhoneBackupError.cancelled
            }
            throw error
        }
        if isCancelled() { throw PhoneBackupError.cancelled }

        let instanceURL = staging.appendingPathComponent("instance.json")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: instanceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw PhoneBackupError.notABackup
        }
        guard let data = try? Data(contentsOf: instanceURL),
              let decoded = try? JSONDecoder().decode(VirtualPhoneInstance.self, from: data) else {
            throw PhoneBackupError.damagedBackup("This ePhone backup is damaged: instance.json cannot be read.")
        }

        var restored = decoded
        let oldID = decoded.id.uuidString
        let newIDString = newID.uuidString
        restored.id = newID
        restored.createdAt = Date()
        restored.diskImagePath = rewrittenPath(decoded.diskImagePath,
                                               oldID: oldID,
                                               newID: newIDString,
                                               fallbackName: "system.img")
        restored.snapshotPath = rewrittenPath(decoded.snapshotPath,
                                              oldID: oldID,
                                              newID: newIDString,
                                              fallbackName: "snapshot.qcow2")
        // A restored phone must boot on the user's request, not show the
        // Setup badge from an interrupted first install.
        restored.isProvisioned = true

        guard let updatedData = try? JSONEncoder().encode(restored) else {
            throw PhoneBackupError.damagedBackup("This ePhone backup is damaged: instance.json cannot be written.")
        }
        try updatedData.write(to: instanceURL, options: .atomic)
        try? fileManager.removeItem(at: staging.appendingPathComponent(".inprogress"))

        let destination = AppPaths.directory(for: newID)
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: staging, to: destination)
        moved = true
        AppPaths.excludeFromBackup(destination)
        progress(1.0)
        return restored
    }

    /// Rewrites a path stored relative to Documents so it points into the new
    /// phone folder. Old backups may carry the old folder id in the path.
    private static func rewrittenPath(_ path: String,
                                      oldID: String,
                                      newID: String,
                                      fallbackName: String) -> String {
        if path.isEmpty {
            return "ePhones/\(newID)/\(fallbackName)"
        }
        if path.range(of: oldID, options: .caseInsensitive) != nil {
            return path.replacingOccurrences(of: oldID, with: newID, options: .caseInsensitive)
        }
        let name = (path as NSString).lastPathComponent
        return "ePhones/\(newID)/\(name.isEmpty ? fallbackName : name)"
    }

    /// Quick check that the last part of the zip (its central directory)
    /// names instance.json. Reads at most 4 MB.
    private static func containsBackupEntry(archive: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: archive) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 22 else { return false }
        let tailLength = UInt64(min(size, 4 * 1_048_576))
        let start = size - tailLength
        guard (try? handle.seek(toOffset: start)) != nil,
              let tail = try? handle.read(upToCount: Int(tailLength)) else { return false }
        let needle = Array("instance.json".utf8)
        let bytes = [UInt8](tail)
        guard bytes.count >= needle.count else { return false }
        var index = 0
        while index + needle.count <= bytes.count {
            if Array(bytes[index..<(index + needle.count)]) == needle { return true }
            index += 1
        }
        return false
    }

    /// True when an export or import error means the user cancelled the work.
    static func isCancellation(_ error: Error) -> Bool {
        if let backup = error as? PhoneBackupError, case .cancelled = backup { return true }
        if let archive = error as? ArchiveError, case .cancelled = archive { return true }
        return false
    }

    // MARK: - Names

    /// Makes a phone name safe for a file name in the Shared folder.
    static func cleanFileName(_ raw: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "/", "\\", ":", "*", "?", "\"", "<", ">", "|":
                continue
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F { continue }
                result.unicodeScalars.append(scalar)
            }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix(".") {
            result.removeFirst()
        }
        if result.isEmpty { result = "ePhone" }
        return String(result.prefix(60))
    }

    /// First free file name for a backup in `folder` (`Name-2.2.6-b73.zip`,
    /// then `Name-2.2.6-b73 (2).zip`, ...).
    static func uniqueDestination(folder: URL, baseName: String) -> URL {
        var candidate = folder.appendingPathComponent("\(baseName).zip")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) (\(index)).zip")
            index += 1
        }
        return candidate
    }

    // MARK: - Error mapping

    private static func mapWriteError(_ error: Error) -> Error {
        if let backupError = error as? PhoneBackupError {
            return backupError
        }
        if let archiveError = error as? ArchiveError {
            return archiveError
        }
        let nsError = error as NSError
        let outOfSpace = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC))
        if outOfSpace {
            return PhoneBackupError.noSpace(requiredBytes: 0, freeBytes: AppPaths.freeSpaceBytes())
        }
        return PhoneBackupError.writeFailed(error.localizedDescription)
    }
}

// MARK: - ZIP writer

/// Streaming ZIP writer: stored entries (method 0), data descriptor with
/// CRC-32 and sizes after each file, ZIP64 extra fields and records when a
/// size or offset does not fit in 32 bits.
private final class ZipWriter {
    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var records: [PhoneBackup.CentralRecord] = []
    /// File entry waiting for its data descriptor.
    private var pendingFile: (entry: PhoneBackup.BackupEntry, name: Data, localOffset: UInt64, zip64: Bool)?

    init(handle: FileHandle) {
        self.handle = handle
    }

    func writeDirectory(_ entry: PhoneBackup.BackupEntry) throws {
        let name = Data(entry.relativePath.utf8)
        let (time, date) = ZipWriter.dosDateTime(entry.modified)
        let flags: UInt16 = 0x0800 // UTF-8 names
        var header = Data()
        header.append(ZipWriter.le32(0x04034B50))
        header.append(ZipWriter.le16(20))            // version needed: 2.0
        header.append(ZipWriter.le16(flags))
        header.append(ZipWriter.le16(0))             // stored
        header.append(ZipWriter.le16(time))
        header.append(ZipWriter.le16(date))
        header.append(ZipWriter.le32(0))             // crc
        header.append(ZipWriter.le32(0))             // compressed size
        header.append(ZipWriter.le32(0))             // uncompressed size
        header.append(ZipWriter.le16(UInt16(name.count)))
        header.append(ZipWriter.le16(0))             // extra length
        let localOffset = offset
        header.append(name)
        try write(header)
        records.append(PhoneBackup.CentralRecord(name: name,
                                                 flags: flags,
                                                 method: 0,
                                                 dosTime: time,
                                                 dosDate: date,
                                                 crc: 0,
                                                 size: 0,
                                                 localOffset: localOffset,
                                                 isDirectory: true))
    }

    func beginFile(_ entry: PhoneBackup.BackupEntry) throws {
        let name = Data(entry.relativePath.utf8)
        let (time, date) = ZipWriter.dosDateTime(entry.modified)
        let flags: UInt16 = 0x0808 // data descriptor + UTF-8 names
        let zip64 = entry.size >= 0xFFFFFFFF
        var extra = Data()
        if zip64 {
            // ZIP64 extended information: sizes are placeholders (zero) in the
            // local header; the real values follow in the data descriptor.
            extra.append(ZipWriter.le16(0x0001))
            extra.append(ZipWriter.le16(16))
            extra.append(ZipWriter.le64(0))
            extra.append(ZipWriter.le64(0))
        }
        var header = Data()
        header.append(ZipWriter.le32(0x04034B50))
        header.append(ZipWriter.le16(zip64 ? 45 : 20))
        header.append(ZipWriter.le16(flags))
        header.append(ZipWriter.le16(0))             // stored
        header.append(ZipWriter.le16(time))
        header.append(ZipWriter.le16(date))
        header.append(ZipWriter.le32(0))             // crc comes in the descriptor
        header.append(ZipWriter.le32(zip64 ? 0xFFFFFFFF : 0))
        header.append(ZipWriter.le32(zip64 ? 0xFFFFFFFF : 0))
        header.append(ZipWriter.le16(UInt16(name.count)))
        header.append(ZipWriter.le16(UInt16(extra.count)))
        let localOffset = offset
        header.append(name)
        header.append(extra)
        try write(header)
        pendingFile = (entry, name, localOffset, zip64)
    }

    func write(_ data: Data) throws {
        if data.isEmpty { return }
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    func endFile(crc: UInt32, size: UInt64) throws {
        guard let pending = pendingFile else { return }
        pendingFile = nil
        // The local header chose a 32-bit or 64-bit data descriptor from
        // the size seen during the scan. A file that grew past 4 GB while
        // it was read cannot be described by that header, so stop instead
        // of writing a cut-off descriptor.
        guard pending.zip64 || size < 0xFFFFFFFF else {
            throw PhoneBackupError.writeFailed("A file grew past 4 GB while the backup was written. Stop the phone and try again.")
        }
        // Data descriptor: signature, CRC-32, compressed and uncompressed size.
        var descriptor = Data()
        descriptor.append(ZipWriter.le32(0x08074B50))
        descriptor.append(ZipWriter.le32(crc))
        if pending.zip64 {
            descriptor.append(ZipWriter.le64(size))
            descriptor.append(ZipWriter.le64(size))
        } else {
            descriptor.append(ZipWriter.le32(UInt32(truncatingIfNeeded: size)))
            descriptor.append(ZipWriter.le32(UInt32(truncatingIfNeeded: size)))
        }
        try write(descriptor)
        let (time, date) = ZipWriter.dosDateTime(pending.entry.modified)
        records.append(PhoneBackup.CentralRecord(name: pending.name,
                                                 flags: 0x0808,
                                                 method: 0,
                                                 dosTime: time,
                                                 dosDate: date,
                                                 crc: crc,
                                                 size: size,
                                                 localOffset: pending.localOffset,
                                                 isDirectory: false))
    }

    /// Writes the central directory, optional ZIP64 end records and the end
    /// of central directory record.
    func finishCentralDirectory() throws {
        let directoryOffset = offset
        for record in records {
            let zip64Size = record.size >= 0xFFFFFFFF
            let zip64Offset = record.localOffset >= 0xFFFFFFFF
            let zip64 = zip64Size || zip64Offset
            var extra = Data()
            if zip64 {
                extra.append(ZipWriter.le16(0x0001))
                var payload = Data()
                if zip64Size {
                    payload.append(ZipWriter.le64(record.size))
                    payload.append(ZipWriter.le64(record.size))
                }
                if zip64Offset {
                    payload.append(ZipWriter.le64(record.localOffset))
                }
                extra.append(ZipWriter.le16(UInt16(payload.count)))
                extra.append(payload)
            }
            var header = Data()
            header.append(ZipWriter.le32(0x02014B50))
            header.append(ZipWriter.le16(45))        // version made by
            header.append(ZipWriter.le16(zip64 ? 45 : 20))
            header.append(ZipWriter.le16(record.flags))
            header.append(ZipWriter.le16(record.method))
            header.append(ZipWriter.le16(record.dosTime))
            header.append(ZipWriter.le16(record.dosDate))
            header.append(ZipWriter.le32(record.crc))
            header.append(ZipWriter.le32(zip64Size ? 0xFFFFFFFF : UInt32(truncatingIfNeeded: record.size)))
            header.append(ZipWriter.le32(zip64Size ? 0xFFFFFFFF : UInt32(truncatingIfNeeded: record.size)))
            header.append(ZipWriter.le16(UInt16(record.name.count)))
            header.append(ZipWriter.le16(UInt16(extra.count)))
            header.append(ZipWriter.le16(0))         // comment length
            header.append(ZipWriter.le16(0))         // disk number start
            header.append(ZipWriter.le16(0))         // internal attributes
            header.append(ZipWriter.le32(record.isDirectory ? 0x10 : 0)) // external attributes
            header.append(ZipWriter.le32(zip64Offset ? 0xFFFFFFFF : UInt32(truncatingIfNeeded: record.localOffset)))
            header.append(record.name)
            header.append(extra)
            try write(header)
        }
        let directorySize = offset - directoryOffset
        let count = UInt64(records.count)
        let needsZip64 = count >= 0xFFFF || directorySize >= 0xFFFFFFFF || directoryOffset >= 0xFFFFFFFF
            || records.contains { $0.size >= 0xFFFFFFFF || $0.localOffset >= 0xFFFFFFFF }
        if needsZip64 {
            let recordOffset = offset
            var record = Data()
            record.append(ZipWriter.le32(0x06064B50))
            record.append(ZipWriter.le64(44))        // size of the rest of the record
            record.append(ZipWriter.le16(45))        // version made by
            record.append(ZipWriter.le16(45))        // version needed
            record.append(ZipWriter.le32(0))         // number of this disk
            record.append(ZipWriter.le32(0))         // disk with the central directory
            record.append(ZipWriter.le64(count))     // entries on this disk
            record.append(ZipWriter.le64(count))     // entries in total
            record.append(ZipWriter.le64(directorySize))
            record.append(ZipWriter.le64(directoryOffset))
            try write(record)
            var locator = Data()
            locator.append(ZipWriter.le32(0x07064B50))
            locator.append(ZipWriter.le32(0))        // disk with the ZIP64 end record
            locator.append(ZipWriter.le64(recordOffset))
            locator.append(ZipWriter.le32(1))        // total disks
            try write(locator)
        }
        var end = Data()
        end.append(ZipWriter.le32(0x06054B50))
        end.append(ZipWriter.le16(0))                // number of this disk
        end.append(ZipWriter.le16(0))                // disk with the central directory
        end.append(ZipWriter.le16(needsZip64 ? 0xFFFF : UInt16(count)))
        end.append(ZipWriter.le16(needsZip64 ? 0xFFFF : UInt16(count)))
        end.append(ZipWriter.le32(needsZip64 ? 0xFFFFFFFF : UInt32(truncatingIfNeeded: directorySize)))
        end.append(ZipWriter.le32(needsZip64 ? 0xFFFFFFFF : UInt32(truncatingIfNeeded: directoryOffset)))
        end.append(ZipWriter.le16(0))                // comment length
        try write(end)
    }

    // MARK: - Little-endian helpers

    private static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }

    private static func le32(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return Data(bytes: &little, count: 4)
    }

    private static func le64(_ value: UInt64) -> Data {
        var little = value.littleEndian
        return Data(bytes: &little, count: 8)
    }

    /// DOS time and date fields for a file date. Dates before 1980 clamp.
    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let month = max(1, min(12, parts.month ?? 1))
        let day = max(1, min(31, parts.day ?? 1))
        let hour = max(0, min(23, parts.hour ?? 0))
        let minute = max(0, min(59, parts.minute ?? 0))
        let second = max(0, min(59, parts.second ?? 0))
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dateField = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dateField)
    }
}
