//
//  QEMUCoreSupport.swift
//  ePhone
//
//  Reports where the app looks for a QEMU core, imports a core the user picks
//  from Files, and asks the bridge to load it.
//
//  iOS rejects executable code that is not signed with the app's certificate.
//  The in-app import is for devices that allow it (for example TrollStore);
//  a normal install needs the core inside the signed app bundle.
//

import Foundation

/// One core search result for a brand.
struct QEMUCoreReport: Equatable {
    let brand: PhoneBrand
    let binaryName: String
    let jitEnabled: Bool
    let expectedFileName: String
    let fallbackFileName: String
    let searchDirectories: [URL]
    let foundFileName: String?
    let foundPath: String?
    let loadedCorePath: String
    let bridgeReportsCore: Bool

    var isAvailable: Bool {
        foundPath != nil || bridgeReportsCore
    }

    var expectedFileNames: [String] {
        expectedFileName == fallbackFileName ? [expectedFileName] : [expectedFileName, fallbackFileName]
    }

    var statusTitle: String {
        isAvailable ? "Core found" : "Core not found"
    }

    var statusDetail: String {
        if isAvailable {
            if let path = foundPath, !path.isEmpty {
                return path
            }
            return loadedCorePath
        }
        return "This app bundle has no QEMU engine. Boot cannot start until a core is added."
    }

    var jitLabel: String {
        jitEnabled ? "JIT build" : "interpreter build"
    }
}

enum QEMUCoreError: LocalizedError {
    case notACore(String)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .notACore(let name):
            return "\(name) is not a QEMU core. Choose a file whose name starts with libqemu-system- and ends with .dylib."
        case .copyFailed(let detail):
            return "The core file could not be copied: \(detail)"
        }
    }
}

enum QEMUCoreSupport {
    /// The name the bridge tries first for the current JIT state.
    static func expectedFileName(for brand: PhoneBrand,
                                 jitEnabled: Bool = JITDetector.current().isActive) -> String {
        let base = brand.architecture.qemuBinaryName
        return "lib\(base)\(jitEnabled ? "-jit" : "-interp").dylib"
    }

    /// The shared name the bridge tries after the JIT-specific name.
    static func fallbackFileName(for brand: PhoneBrand) -> String {
        "lib\(brand.architecture.qemuBinaryName).dylib"
    }

    /// Every folder QEMUBridge.m searches, in the same order.
    static func searchDirectories() -> [URL] {
        let bundle = Bundle.main
        var directories: [URL] = []

        if let privateFrameworks = bundle.privateFrameworksPath {
            directories.append(URL(fileURLWithPath: privateFrameworks, isDirectory: true))
        }
        directories.append(bundle.bundleURL.appendingPathComponent("Frameworks", isDirectory: true))
        if let resources = bundle.resourceURL {
            directories.append(resources)
            directories.append(resources.appendingPathComponent("qemu", isDirectory: true))
        }
        directories.append(AppPaths.documents.appendingPathComponent("cores", isDirectory: true))
        directories.append(AppPaths.documents)
        directories.append(URL(fileURLWithPath: "/usr/lib", isDirectory: true))
        directories.append(URL(fileURLWithPath: "/usr/local/lib", isDirectory: true))

        var seen = Set<String>()
        return directories.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    static func report(for brand: PhoneBrand, jitEnabled: Bool? = nil) -> QEMUCoreReport {
        let jit = jitEnabled ?? JITDetector.current().isActive
        let expected = expectedFileName(for: brand, jitEnabled: jit)
        let fallback = fallbackFileName(for: brand)
        let directories = searchDirectories()
        let loaded = String(cString: ephone_qemu_core_path())
        let bridgeCore = ephone_qemu_core_available() == 1

        var foundName: String?
        var foundPath: String?
        for name in [expected, fallback] where foundPath == nil {
            for directory in directories {
                let candidate = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    foundName = name
                    foundPath = candidate.path
                    break
                }
            }
        }
        if foundPath == nil, !loaded.isEmpty {
            foundPath = loaded
            foundName = (loaded as NSString).lastPathComponent
        }

        return QEMUCoreReport(brand: brand,
                              binaryName: brand.architecture.qemuBinaryName,
                              jitEnabled: jit,
                              expectedFileName: expected,
                              fallbackFileName: fallback,
                              searchDirectories: directories,
                              foundFileName: foundName,
                              foundPath: foundPath,
                              loadedCorePath: loaded,
                              bridgeReportsCore: bridgeCore)
    }

    /// True when any core in the app can serve a brand.
    static func hasAnyCore() -> Bool {
        if ephone_qemu_core_available() == 1 {
            return true
        }
        for brand in [PhoneBrand.android, .iphone] {
            for jit in [true, false] {
                if report(for: brand, jitEnabled: jit).isAvailable {
                    return true
                }
            }
        }
        return false
    }

    /// Copies a user-picked dylib into Documents/cores so the bridge can find it.
    @discardableResult
    static func importCore(from source: URL, for brand: PhoneBrand) throws -> URL {
        let name = source.lastPathComponent
        guard name.hasSuffix(".dylib"), name.hasPrefix("libqemu-system-") else {
            throw QEMUCoreError.notACore(name)
        }

        let didAccess = source.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                source.stopAccessingSecurityScopedResource()
            }
        }

        let directory = AppPaths.documents.appendingPathComponent("cores", isDirectory: true)
        do {
            try AppPaths.ensureDirectory(directory)
            let destination = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            return destination
        } catch {
            throw QEMUCoreError.copyFailed(error.localizedDescription)
        }
    }

    /// Asks the bridge to dlopen the matching core from its search paths.
    static func loadCore(for brand: PhoneBrand) -> (success: Bool, message: String) {
        let jit = JITDetector.current().isActive
        let binaryName = brand.architecture.qemuBinaryName
        let loaded = binaryName.withCString { ephone_qemu_load_core($0, jit ? 1 : 0) }
        let message = String(cString: ephone_qemu_last_error())
        return (loaded == 1, message)
    }
}
