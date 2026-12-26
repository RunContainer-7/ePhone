//
//  LibraryStore.swift
//  ePhone
//
//  Persists the virtual phone library under Documents/ePhones.
//

import Foundation

enum LibraryStoreError: LocalizedError {
    case cannotClone(String)

    var errorDescription: String? {
        switch self {
        case .cannotClone(let detail):
            return "Cannot clone the device: \(detail)"
        }
    }
}

/// Counts from one tap RAM optimisation across the library.
struct RAMOptimisationSummary {
    var updated = 0
    var unchanged = 0
    var skipped = 0
    var failed = 0
    var firstError: String?
}

/// One phone backup export or import running in the background. The Library
/// shows it as a banner with a progress bar and a Cancel button.
struct BackupActivity: Equatable {
    enum Kind: Equatable {
        case export
        case importing
    }

    var kind: Kind
    var title: String
    var detail: String
    var progress: Double
}

/// Thread-safe cancel flag shared by the store and the background backup
/// work. PhoneBackup and the ZIP extractor poll it while they stream.
private final class BackupCancelFlag {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

final class LibraryStore: ObservableObject {
    @Published private(set) var instances: [VirtualPhoneInstance] = []
    @Published private(set) var lastError: String?
    /// Source phones with a clone running now. The row disables Clone while
    /// its id is in this set, so one tap cannot start two copies.
    @Published private(set) var cloningSourceIDs: Set<UUID> = []
    /// Message for the one-time RAM tuning banner shown after an update.
    @Published var autotuneNotice: String?
    /// Export or import running in the background, shown as a Library banner.
    @Published private(set) var backupActivity: BackupActivity?

    private let fileManager = FileManager.default
    /// Runs backup exports and imports off the main thread, one at a time.
    private let backupQueue = DispatchQueue(label: "ephone.backup", qos: .userInitiated)
    private var backupCancelFlag: BackupCancelFlag?
    private static let ramAutotuneKey = "ephone.ramAutotuneBuild"
    /// Clone names reserved by copies still in progress.
    private var pendingCloneNames: Set<String> = []

    init() {
        reload(cleanupOrphans: true)
    }

    /// Scans the library folder and loads every instance.json. On app launch
    /// (`cleanupOrphans`) it also removes device folders that never got an
    /// instance.json (an interrupted setup), old download temp files and the
    /// archive cache folder that older builds kept, so downloads cannot hold
    /// storage.
    func reload(cleanupOrphans: Bool = false) {
        do {
            try AppPaths.ensureDirectory(AppPaths.ephonesRoot)
            AppPaths.excludeFromBackup(AppPaths.ephonesRoot)
            // The Shared folder holds phone backups and files the user wants
            // to reach from the Files app. It is created on every launch.
            try? AppPaths.ensureDirectory(AppPaths.sharedFolder)
            // Cores imported before this build (or copied in by hand) get the
            // same backup exclusion as phone folders.
            let cores = AppPaths.documents.appendingPathComponent("cores", isDirectory: true)
            if fileManager.fileExists(atPath: cores.path) {
                AppPaths.excludeFromBackup(cores)
            }
            let folders = try fileManager.contentsOfDirectory(at: AppPaths.ephonesRoot,
                                                              includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: [.skipsHiddenFiles])
            var loaded: [VirtualPhoneInstance] = []
            var seenIDs = Set<UUID>()
            for folder in folders {
                let values = try? folder.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true else { continue }
                if cleanupOrphans {
                    removeInterruptedWork(in: folder)
                }
                let instanceURL = folder.appendingPathComponent("instance.json")
                let hasManifest = fileManager.fileExists(atPath: instanceURL.path)
                let decoded = (try? Data(contentsOf: instanceURL)).flatMap {
                    try? JSONDecoder().decode(VirtualPhoneInstance.self, from: $0)
                }
                guard let instance = decoded else {
                    // Remove only a folder that never got a manifest or was
                    // still being set up (.inprogress marker). A manifest that
                    // exists but cannot be read is kept, because the folder
                    // may hold a phone's disks and data.
                    let marker = folder.appendingPathComponent(".inprogress")
                    if cleanupOrphans, !hasManifest || fileManager.fileExists(atPath: marker.path) {
                        try? fileManager.removeItem(at: folder)
                    }
                    continue
                }
                // The folder name and the manifest id must agree. A copied or
                // renamed folder must not point at (and later delete or boot)
                // another phone's folder. Skip it and leave its files alone.
                guard folder.lastPathComponent.caseInsensitiveCompare(instance.id.uuidString) == .orderedSame else {
                    continue
                }
                // A completed phone should not keep the in-progress marker.
                let marker = folder.appendingPathComponent(".inprogress")
                if fileManager.fileExists(atPath: marker.path) {
                    try? fileManager.removeItem(at: marker)
                }
                // A copied folder can carry the same id as another phone.
                // Keep the first match so two rows never delete each other.
                guard seenIDs.insert(instance.id).inserted else { continue }
                loaded.append(instance)
            }
            if cleanupOrphans {
                sweepCloneStaging()
                sweepDownloadTemps()
                ArchiveCacheCleanup.removeLegacyFolder()
            }
            instances = loaded.sorted { $0.createdAt > $1.createdAt }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Removes files an interrupted GSI add or download left in a phone
    /// folder. Called only at launch, when no import can be running. A valid
    /// gsi-old.img without gsi.img is the phone's only image, so it is put
    /// back as gsi.img instead of being deleted.
    private func removeInterruptedWork(in folder: URL) {
        let destination = folder.appendingPathComponent(GSIImporter.fileName)
        let backup = folder.appendingPathComponent("gsi-old.img")
        let hasDestination = fileManager.fileExists(atPath: destination.path)
        let hasBackup = fileManager.fileExists(atPath: backup.path)
        if let manifest = DeviceManifest.load(from: folder) {
            let manifestUsesGSI = !(manifest.gsiDisk ?? "").isEmpty
            if !manifestUsesGSI {
                // The manifest has no GSI, so a leftover image is an orphan
                // from an interrupted import and only holds space.
                if hasDestination { try? fileManager.removeItem(at: destination) }
                if hasBackup { try? fileManager.removeItem(at: backup) }
            } else if !hasDestination, hasBackup {
                // The import stopped after setting the old image aside. Put
                // it back so the phone keeps its system image.
                try? fileManager.moveItem(at: backup, to: destination)
            } else if hasDestination, hasBackup {
                // The new import finished and the old image is no longer used.
                try? fileManager.removeItem(at: backup)
            }
        } else if !hasDestination, hasBackup {
            // No readable manifest: recover the only image left.
            try? fileManager.moveItem(at: backup, to: destination)
        }
        for name in ["gsi-staging", "gsi-new.img", "gsi-download.bin"] {
            let url = folder.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path) {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    /// Removes hidden clone staging folders left by an interrupted clone.
    private func sweepCloneStaging() {
        guard let entries = try? fileManager.contentsOfDirectory(at: AppPaths.ephonesRoot,
                                                                 includingPropertiesForKeys: nil,
                                                                 options: []) else {
            return
        }
        for entry in entries where entry.lastPathComponent.hasPrefix(".clone-")
            || entry.lastPathComponent.hasPrefix(".import-") {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Removes leftover download files in the temp folder at launch: URLSession
    /// partial downloads, old .download files and interrupted iPhone IPSW
    /// downloads. Nothing is downloading when the store is created.
    private func sweepDownloadTemps() {
        let tmp = fileManager.temporaryDirectory
        guard let entries = try? fileManager.contentsOfDirectory(at: tmp,
                                                                 includingPropertiesForKeys: nil,
                                                                 options: []) else {
            return
        }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("CFNetworkDownload_") || entry.pathExtension.lowercased() == "download"
                || (name.hasPrefix("ephone-iphone3g-") && entry.pathExtension.lowercased() == "ipsw") else {
                continue
            }
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Adds or replaces an instance and writes instance.json. Returns false
    /// when the manifest could not be written; `lastError` says why.
    @discardableResult
    func save(_ instance: VirtualPhoneInstance) -> Bool {
        do {
            try AppPaths.ensureDirectory(instance.directoryURL)
            let data = try JSONEncoder().encode(instance)
            try data.write(to: instance.directoryURL.appendingPathComponent("instance.json"), options: .atomic)
            if let index = instances.firstIndex(where: { $0.id == instance.id }) {
                instances[index] = instance
            } else {
                instances.insert(instance, at: 0)
            }
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Deletes the instance and its folder. Returns true when the folder is
    /// gone. On failure the item stays in the list and `lastError` says why.
    @discardableResult
    func delete(_ instance: VirtualPhoneInstance) -> Bool {
        lastError = nil
        do {
            if fileManager.fileExists(atPath: instance.directoryURL.path) {
                try fileManager.removeItem(at: instance.directoryURL)
            }
            instances.removeAll { $0.id == instance.id }
            return true
        } catch {
            // Keep the item only when the folder is really still on disk.
            if !fileManager.fileExists(atPath: instance.directoryURL.path) {
                instances.removeAll { $0.id == instance.id }
            }
            lastError = error.localizedDescription
            return false
        }
    }

    /// Copies the device folder under a new UUID in the background and adds
    /// the clone when it is complete. Big phones (6 GB or more) never block
    /// the main thread, and a failed or interrupted clone leaves no folder:
    /// the copy is staged in a hidden folder and renamed into place last.
    /// `completion` runs on the main thread with true when the clone was added
    /// and false when it failed (`lastError` says why). A second tap on a phone
    /// whose clone is still running is ignored.
    func clone(_ instance: VirtualPhoneInstance, completion: ((Bool) -> Void)? = nil) {
        guard !cloningSourceIDs.contains(instance.id) else { return }
        let source = instance.directoryURL
        guard fileManager.fileExists(atPath: source.path) else {
            lastError = "The phone folder is missing."
            completion?(false)
            return
        }
        let newID = UUID()
        let cloneName = uniqueName(for: "\(instance.name) Copy")
        pendingCloneNames.insert(cloneName)
        cloningSourceIDs.insert(instance.id)
        let sourceID = instance.id
        let staging = AppPaths.ephonesRoot.appendingPathComponent(".clone-\(newID.uuidString)")
        let bytes = directorySize(source)
        let free = AppPaths.freeSpaceBytes()
        if free > 0, free < bytes + 256 * 1_048_576 {
            lastError = LibraryStoreError.cannotClone("not enough free space. Free some space and try again.").localizedDescription
            pendingCloneNames.remove(cloneName)
            cloningSourceIDs.remove(instance.id)
            completion?(false)
            return
        }
        lastError = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try AppPaths.ensureDirectory(AppPaths.ephonesRoot)
                try? self.fileManager.removeItem(at: staging)
                try self.fileManager.copyItem(at: source, to: staging)
                try? self.fileManager.removeItem(at: staging.appendingPathComponent(".inprogress"))
                var copy = instance
                copy.id = newID
                copy.name = cloneName
                copy.diskImagePath = instance.diskImagePath.replacingOccurrences(of: instance.id.uuidString,
                                                                                with: newID.uuidString)
                copy.snapshotPath = instance.snapshotPath.replacingOccurrences(of: instance.id.uuidString,
                                                                              with: newID.uuidString)
                copy.createdAt = Date()
                let data = try JSONEncoder().encode(copy)
                try data.write(to: staging.appendingPathComponent("instance.json"), options: .atomic)
                let destination = AppPaths.directory(for: newID)
                try self.fileManager.moveItem(at: staging, to: destination)
                AppPaths.excludeFromBackup(destination)
                DispatchQueue.main.async {
                    self.finishClone(sourceID: sourceID, copy: copy, name: cloneName, error: nil, completion: completion)
                }
            } catch {
                try? self.fileManager.removeItem(at: staging)
                let message = LibraryStoreError.cannotClone(error.localizedDescription).localizedDescription
                DispatchQueue.main.async {
                    self.finishClone(sourceID: sourceID, copy: nil, name: cloneName, error: message, completion: completion)
                }
            }
        }
    }

    /// Ends a clone on the main thread: clears the busy state, adds the copy
    /// once, records the result and tells the caller.
    private func finishClone(sourceID: UUID,
                             copy: VirtualPhoneInstance?,
                             name: String,
                             error: String?,
                             completion: ((Bool) -> Void)?) {
        pendingCloneNames.remove(name)
        cloningSourceIDs.remove(sourceID)
        if let copy = copy, !instances.contains(where: { $0.id == copy.id }) {
            instances.insert(copy, at: 0)
        }
        lastError = error
        completion?(error == nil)
    }

    /// Total size of all files in a folder, in bytes.
    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(at: url,
                                                      includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                      options: []) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// Renames an instance and persists it.
    func rename(_ instance: VirtualPhoneInstance, to newName: String) {
        var updated = instance
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmed.isEmpty ? instance.name : trimmed
        save(updated)
    }

    /// Marks the instance as provisioned after the pipeline finishes.
    @discardableResult
    func markProvisioned(_ instance: VirtualPhoneInstance) -> Bool {
        var updated = instance
        updated.isProvisioned = true
        return save(updated)
    }

    /// Changes the guest RAM of an existing phone and writes instance.json.
    /// Returns true when the new value was saved. The value is clamped to the
    /// profile limits and the iOS headroom by GuestResources at boot time.
    @discardableResult
    func setRAM(_ ramMB: Int, for instance: VirtualPhoneInstance) -> Bool {
        var updated = instance
        updated.ramMB = max(256, ramMB)
        save(updated)
        return lastError == nil
    }

    /// Sets every QEMU phone to the RAM recommended for this iPhone. Only the
    /// fixed-RAM iPhone 3G is skipped.
    @discardableResult
    func optimiseRAM(using profile: DeviceProfile) -> RAMOptimisationSummary {
        var summary = RAMOptimisationSummary()
        for instance in instances {
            if instance.brand == .iphone {
                summary.skipped += 1
                continue
            }
            let manifest = DeviceManifest.load(from: instance.directoryURL)
            let limits = GuestResources.ramLimits(brand: instance.brand,
                                                  manifest: manifest,
                                                  gsiAttached: GSIImporter.isGSIPhone(instance))
            let target = profile.recommendedRAM(for: limits)
            if target == instance.ramMB {
                summary.unchanged += 1
                continue
            }
            if setRAM(target, for: instance) {
                summary.updated += 1
            } else {
                summary.failed += 1
                if summary.firstError == nil { summary.firstError = lastError }
            }
        }
        return summary
    }

    /// Applies the recommended guest RAM once per installed build. Phones
    /// made with an older build get the new recommendation without a tap, and
    /// the "Optimise all phones" button stays available for later.
    func applyRecommendedRAMOnce() {
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.ramAutotuneKey) != build else { return }
        // A clean first reload has no phones. Mark the build done so the RAM
        // chosen for the first phone is never overwritten on the next launch;
        // a failed reload keeps the key unset and retries next launch.
        guard !instances.isEmpty else {
            if lastError == nil {
                defaults.set(build, forKey: Self.ramAutotuneKey)
            }
            return
        }

        let summary = optimiseRAM(using: DeviceProfile.current())
        // A failed save is retried on the next launch.
        if summary.failed == 0 {
            defaults.set(build, forKey: Self.ramAutotuneKey)
        }
        var parts: [String] = []
        if summary.updated > 0 {
            parts.append("updated \(summary.updated) phone\(summary.updated == 1 ? "" : "s")")
        }
        if summary.unchanged > 0 {
            parts.append("\(summary.unchanged) already at the recommended RAM")
        }
        if summary.skipped > 0 {
            parts.append("skipped \(summary.skipped) phone\(summary.skipped == 1 ? "" : "s") with fixed RAM")
        }
        if summary.failed > 0 {
            parts.append("\(summary.failed) could not be saved")
        }
        if summary.updated > 0 || summary.failed > 0 {
            var text = "RAM tuned for this iPhone: " + parts.joined(separator: ", ") + "."
            if summary.failed > 0, let error = summary.firstError {
                text += " \(error)"
            }
            autotuneNotice = text
        }
    }

    /// Hides the RAM tuning banner until the next build.
    func dismissAutotuneNotice() {
        autotuneNotice = nil
    }

    /// A name that does not collide with an existing device or a clone that
    /// is still being copied.
    func uniqueName(for base: String) -> String {
        let existing = Set(instances.map { $0.name }).union(pendingCloneNames)
        if !existing.contains(base) {
            return base
        }
        var index = 2
        while existing.contains("\(base) \(index)") {
            index += 1
        }
        return "\(base) \(index)"
    }

    // MARK: - Phone backups

    /// Saves the phone folder as a zip in the Shared folder, off the main
    /// thread. `completion` runs on the main thread with the new zip URL or an
    /// error. Does nothing while another backup runs.
    func exportBackup(_ instance: VirtualPhoneInstance, completion: @escaping (Result<URL, Error>) -> Void) {
        guard backupActivity == nil else { return }
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.2.6"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        let flag = BackupCancelFlag()
        backupCancelFlag = flag
        backupActivity = BackupActivity(kind: .export,
                                        title: "Exporting \(instance.name)",
                                        detail: "Preparing the backup…",
                                        progress: 0)
        backupQueue.async { [weak self] in
            var lastReport = Date.distantPast
            let report: (Double) -> Void = { value in
                let clamped = min(max(value, 0), 1)
                let now = Date()
                guard clamped >= 1 || now.timeIntervalSince(lastReport) >= 0.05 else { return }
                lastReport = now
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupActivity?.progress = clamped
                    self.backupActivity?.detail = "\(Int((clamped * 100).rounded()))%"
                }
            }
            do {
                let folder = AppPaths.sharedFolder
                try AppPaths.ensureDirectory(folder)
                let url = try PhoneBackup.export(instance: instance,
                                                 toFolder: folder,
                                                 version: version,
                                                 build: build,
                                                 progress: report,
                                                 isCancelled: { flag.isCancelled })
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupCancelFlag = nil
                    self.backupActivity = nil
                    completion(.success(url))
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupCancelFlag = nil
                    self.backupActivity = nil
                    completion(.failure(error))
                }
            }
        }
    }

    /// Restores a phone from a backup zip as a new phone, off the main thread.
    /// The zip keeps its security-scoped access if one is needed.
    /// `completion` runs on the main thread with the new phone or an error.
    /// The original phone stays unchanged; the new phone gets a free name.
    func importBackup(from url: URL, completion: @escaping (Result<VirtualPhoneInstance, Error>) -> Void) {
        guard backupActivity == nil else { return }
        let flag = BackupCancelFlag()
        backupCancelFlag = flag
        let scoped = url.startAccessingSecurityScopedResource()
        let newID = UUID()
        backupActivity = BackupActivity(kind: .importing,
                                        title: "Importing \(url.lastPathComponent)",
                                        detail: "Reading the backup…",
                                        progress: 0)
        backupQueue.async { [weak self] in
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            var lastReport = Date.distantPast
            let report: (Double) -> Void = { value in
                let clamped = min(max(value, 0), 1)
                let now = Date()
                guard clamped >= 1 || now.timeIntervalSince(lastReport) >= 0.05 else { return }
                lastReport = now
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupActivity?.progress = clamped
                    self.backupActivity?.detail = "\(Int((clamped * 100).rounded()))%"
                }
            }
            do {
                let imported = try PhoneBackup.importBackup(from: url,
                                                           newID: newID,
                                                           progress: report,
                                                           isCancelled: { flag.isCancelled })
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupCancelFlag = nil
                    self.backupActivity = nil
                    var finished = imported
                    // The imported phone is not in the list yet, so a name
                    // that is free now stays free even when it equals the
                    // original phone's name.
                    let name = self.uniqueName(for: imported.name)
                    if name != imported.name {
                        finished.name = name
                        try? JSONEncoder().encode(finished).write(to: finished.directoryURL.appendingPathComponent("instance.json"),
                                                                 options: .atomic)
                    }
                    self.reload()
                    completion(.success(finished))
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self = self, self.backupCancelFlag === flag else { return }
                    self.backupCancelFlag = nil
                    self.backupActivity = nil
                    completion(.failure(error))
                }
            }
        }
    }

    /// Stops the running export or import at its next chunk boundary. The
    /// partial zip or the staging folder is removed, and the activity banner
    /// closes when the work ends.
    func cancelBackup() {
        backupCancelFlag?.cancel()
        backupActivity?.detail = "Cancelling…"
    }
}
