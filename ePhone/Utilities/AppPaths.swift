//
//  AppPaths.swift
//  ePhone
//
//  Stable locations for device folders. Device models store paths relative to
//  the Documents folder, because the absolute container path changes when the
//  app is updated.
//

import Foundation

enum AppPaths {
    /// Documents folder of the app.
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Root of every virtual phone.
    static var ephonesRoot: URL {
        documents.appendingPathComponent("ePhones", isDirectory: true)
    }

    /// Folder for one device.
    static func directory(for id: UUID) -> URL {
        ephonesRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Shared folder for phone backups and files the user wants to reach from
    /// the Files app (On My iPhone → ePhone → Shared).
    static var sharedFolder: URL {
        documents.appendingPathComponent("Shared", isDirectory: true)
    }

    /// Creates the Shared folder when it does not exist and returns its URL.
    /// Returns nil when a file with the same name is in the way.
    @discardableResult
    static func ensureSharedFolder() -> URL? {
        do {
            try ensureDirectory(sharedFolder)
            return sharedFolder
        } catch {
            return nil
        }
    }

    /// Converts a relative path into an absolute URL.
    static func absoluteURL(for relativePath: String) -> URL {
        if relativePath.hasPrefix("/") {
            return URL(fileURLWithPath: relativePath)
        }
        return documents.appendingPathComponent(relativePath)
    }

    /// Converts an absolute URL under Documents into a relative path.
    static func relativePath(for url: URL) -> String {
        let documentPath = documents.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        // Require a folder boundary, so a sibling folder that shares the
        // Documents prefix is not treated as part of Documents.
        let prefix = documentPath.hasSuffix("/") ? documentPath : documentPath + "/"
        guard path.hasPrefix(prefix) else {
            return path
        }
        var relative = String(path.dropFirst(documentPath.count))
        while relative.hasPrefix("/") {
            relative.removeFirst()
        }
        return relative
    }

    /// Creates a folder when it does not exist.
    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
    }

    /// Asks iCloud not to back up a folder of large, replaceable files such as
    /// phone disks and imported cores.
    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    /// Free space on the device in bytes.
    static func freeSpaceBytes() -> Int64 {
        do {
            let values = try documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage {
                return Int64(capacity)
            }
        } catch {
            return 0
        }
        return 0
    }

    /// Total device capacity in bytes.
    static func totalSpaceBytes() -> Int64 {
        do {
            let values = try documents.resourceValues(forKeys: [.volumeTotalCapacityKey])
            if let capacity = values.volumeTotalCapacity {
                return Int64(capacity)
            }
        } catch {
            return 0
        }
        return 0
    }
}
