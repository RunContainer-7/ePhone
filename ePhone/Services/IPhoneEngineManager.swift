//
//  IPhoneEngineManager.swift
//  ePhone
//
//  Runs the iPhone 3G tile (iPhone OS 3.1.3, 7E18) on the bundled S5LBox
//  S5L8900 engine. Also downloads, verifies and imports Apple's iPhone 3G
//  firmware and prepares the writable root filesystem image.
//

import Foundation
import Combine
import CoreGraphics
import CryptoKit
import UIKit

// MARK: - Engine state

enum IPhoneEngineState: Equatable {
    case idle
    case starting
    case running
    case stopped
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .starting: return "Starting"
        case .running: return "Running"
        case .stopped: return "Stopped"
        case .failed: return "Stopped"
        }
    }

    var isActive: Bool {
        self == .starting || self == .running
    }

    var errorText: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

// MARK: - Engine manager

/// Owns one S5LBox machine. Every call that touches the C handle happens on a
/// single worker thread: the machine is created there, run there, fed touch
/// and button input there, and freed there. The UI only reads published state
/// and the latest frame.
final class IPhoneEngineManager: ObservableObject {
    let instance: VirtualPhoneInstance

    @Published private(set) var state: IPhoneEngineState = .idle
    @Published private(set) var statusLine = "Ready"
    @Published private(set) var consoleText = ""
    @Published private(set) var instructionCount: UInt64 = 0
    @Published private(set) var hasFrame = false

    private let firmwareDir: URL
    private let workDir: URL
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)

    /// One S5LBox machine at a time for the whole process. The machine uses
    /// fixed work paths, so a new screen must wait for the old worker to free
    /// them before it starts.
    private static let workerGate = NSLock()
    private static var runningWorkers = 0
    private var bootWaitToken = 0

    private var frameImage: CGImage?
    /// Last real RGBA frame copied from the guest, kept so a PNG thumbnail can
    /// be written when the worker stops (the machine is gone by then).
    private var lastFramePixels: [UInt8]?
    private var lastFrameWidth = 0
    private var lastFrameHeight = 0
    private var workerAlive = false
    private var stopRequested = false
    private var pendingTouches: [(phase: Int32, x: Int32, y: Int32)] = []
    private var pendingButtons: [(button: Int32, pressed: Bool)] = []
    private var pendingPulses: [ButtonPulse] = []

    private struct ButtonPulse {
        let button: Int32
        let releaseAt: UInt64
    }

    private static let chunkInstructions: UInt32 = 200_000
    private static let frameInterval: UInt64 = 66_000_000   // about 15 fps
    private static let reportInterval: UInt64 = 250_000_000 // 4 times a second
    private static let pulseDuration: UInt64 = 180_000_000  // 180 ms hold

    init(instance: VirtualPhoneInstance) {
        self.instance = instance
        self.firmwareDir = instance.directoryURL.appendingPathComponent("firmware", isDirectory: true)
        self.workDir = instance.directoryURL.appendingPathComponent("work", isDirectory: true)
    }

    deinit {
        lock.lock()
        stopRequested = true
        let alive = workerAlive
        lock.unlock()
        if alive {
            _ = finished.wait(timeout: .now() + 3)
        }
    }

    // MARK: Public controls

    func boot() {
        bootWaitToken += 1
        boot(waitAttempts: 0, token: bootWaitToken)
    }

    /// Waits up to about six seconds for a previous screen's S5LBox worker to
    /// finish stopping, then starts. Opening the same phone again right after
    /// closing it can arrive before the old worker has freed the work disk.
    private func boot(waitAttempts: Int, token: Int) {
        guard token == bootWaitToken else { return }
        lock.lock()
        let alreadyAlive = workerAlive
        lock.unlock()
        if alreadyAlive { return }

        Self.workerGate.lock()
        let otherWorkers = Self.runningWorkers
        Self.workerGate.unlock()
        if otherWorkers > 0 {
            guard waitAttempts < 40 else {
                state = .failed("The previous iPhone is still stopping. Wait a moment and tap Boot again.")
                statusLine = "Previous iPhone still stopping"
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.boot(waitAttempts: waitAttempts + 1, token: token)
            }
            return
        }

        lock.lock()
        if workerAlive {
            lock.unlock()
            return
        }
        workerAlive = true
        stopRequested = false
        pendingTouches.removeAll()
        pendingButtons.removeAll()
        pendingPulses.removeAll()
        lock.unlock()

        // Drop a signal left by an earlier worker so deinit never mistakes it
        // for this worker finishing.
        _ = finished.wait(timeout: .now())

        state = .starting
        statusLine = "Starting iPhone OS…"
        consoleText = ""
        instructionCount = 0
        hasFrame = false

        Self.workerGate.lock()
        Self.runningWorkers += 1
        Self.workerGate.unlock()

        // Hold self until the worker ends, so the gate count is always
        // released and the machine always finishes its stop.
        let thread = Thread { self.workerMain() }
        thread.name = "ePhone.iPhoneEngine"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Asks the worker to stop. The state moves to stopped on the main queue
    /// once the machine is freed.
    func powerOff() {
        bootWaitToken += 1
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    /// Guest pixel coordinates: x in 0..319, y in 0..479.
    func sendTouch(phase: Int, x: Double, y: Double) {
        let px = Int32(min(max(x, 0), Double(S5L_IPHONE_FRAME_WIDTH - 1)).rounded())
        let py = Int32(min(max(y, 0), Double(S5L_IPHONE_FRAME_HEIGHT - 1)).rounded())
        lock.lock()
        if pendingTouches.count < 64 {
            pendingTouches.append((Int32(phase), px, py))
        }
        lock.unlock()
    }

    /// A short press that releases itself after the guest debounce time.
    func tap(button: Int) {
        let code = Int32(button)
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        pendingButtons.append((code, true))
        pendingPulses.append(ButtonPulse(button: code, releaseAt: now + Self.pulseDuration))
        lock.unlock()
    }

    /// Latest screen frame, or nil before the guest has drawn one.
    func latestFrame() -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        return frameImage
    }

    // MARK: Worker

    fileprivate var shouldStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    private func workerMain() {
        defer {
            lock.lock()
            workerAlive = false
            lock.unlock()
            Self.workerGate.lock()
            Self.runningWorkers -= 1
            Self.workerGate.unlock()
            finished.signal()
        }

        let fw = firmwareDir.path
        let work = workDir.path
        var detail = [CChar](repeating: 0, count: 1024)

        let readiness = s5l_iphone_probe(fw, work, &detail, detail.count)
        if readiness == S5L_IPHONE_NEEDS_WORK_IMAGE {
            publishStatus("Preparing the iPhone disk…")
            // A copy of about 450 MB: report progress and let Power Off or a
            // closed screen cancel it through the S5LBox cancel callback.
            let progressBox = InstallProgressBox { [weak self] _, _, done, total in
                let fraction = total > 0 ? min(1.0, Double(done) / Double(total)) : 0
                self?.publishStatus("Preparing the iPhone disk… \(Int(fraction * 100))%")
            }
            let progressPointer = Unmanaged.passUnretained(progressBox).toOpaque()
            let enginePointer = Unmanaged.passUnretained(self).toOpaque()
            let rc = withExtendedLifetime(progressBox) {
                s5l_iphone_provision(fw,
                                     work,
                                     iphoneCopyProgressCallback,
                                     progressPointer,
                                     iphoneEngineStopCallback,
                                     enginePointer,
                                     &detail,
                                     detail.count)
            }
            if shouldStop {
                finishStopped()
                return
            }
            if rc != 0 {
                finishWithFailure("The iPhone disk could not be prepared. \(cString(detail))")
                return
            }
        } else if readiness != S5L_IPHONE_READY {
            let reason = cString(detail)
            finishWithFailure(reason.isEmpty ? "The iPhone firmware files are incomplete." : reason)
            return
        }

        if shouldStop {
            finishStopped()
            return
        }

        guard let iphone = s5l_iphone_create() else {
            finishWithFailure("The S5LBox engine could not start.")
            return
        }
        defer { s5l_iphone_destroy(iphone) }

        var summary = [CChar](repeating: 0, count: 256)
        let rc = s5l_iphone_start(iphone, fw, work, &summary, summary.count, &detail, detail.count)
        if rc != 0 {
            let reason = cString(detail)
            finishWithFailure(reason.isEmpty ? "iPhone OS could not start." : reason)
            return
        }

        publish(.running, status: "Booting iPhone OS…")

        var lastFrameAt: UInt64 = 0
        var lastReportAt: UInt64 = 0
        var lastConsole = ""
        var lastStatus = ""
        var lastInstructions: UInt64 = .max
        var announcedFrame = false

        while !shouldStop {
            let now = DispatchTime.now().uptimeNanoseconds
            drainInput(iphone, now: now)

            let result = s5l_iphone_run(iphone, Self.chunkInstructions)

            if now &- lastFrameAt >= Self.frameInterval {
                lastFrameAt = now
                if publishFrame(iphone) && !announcedFrame {
                    announcedFrame = true
                    DispatchQueue.main.async {
                        self.hasFrame = true
                    }
                }
            }
            if now &- lastReportAt >= Self.reportInterval {
                lastReportAt = now
                let status = cStringCopy(s5l_iphone_status(iphone))
                if status != lastStatus {
                    lastStatus = status
                    publishStatus(status)
                }
                let console = cStringCopy(s5l_iphone_console(iphone))
                if console != lastConsole {
                    lastConsole = console
                    publishConsole(console)
                }
                let count = s5l_iphone_instructions(iphone)
                if count != lastInstructions {
                    lastInstructions = count
                    publishInstructions(count)
                }
            }

            if result != 0 {
                let status = cStringCopy(s5l_iphone_status(iphone))
                let console = cStringCopy(s5l_iphone_console(iphone))
                publishConsole(console)
                publishInstructions(s5l_iphone_instructions(iphone))
                publishFrame(iphone)
                saveThumbnail()
                if result == 1 {
                    publish(.stopped, status: "iPhone OS powered off")
                } else {
                    let reason = status.isEmpty ? "The guest stopped with a fault." : status
                    publish(.failed(reason), status: status.isEmpty ? "Fault" : status)
                }
                return
            }
        }

        publishFrame(iphone)
        publishInstructions(s5l_iphone_instructions(iphone))
        finishStopped()
    }

    private func drainInput(_ iphone: OpaquePointer, now: UInt64) {
        lock.lock()
        let touches = pendingTouches
        pendingTouches.removeAll()
        let buttons = pendingButtons
        pendingButtons.removeAll()
        var dueReleases: [Int32] = []
        var keepPulses: [ButtonPulse] = []
        for pulse in pendingPulses {
            if now >= pulse.releaseAt {
                dueReleases.append(pulse.button)
            } else {
                keepPulses.append(pulse)
            }
        }
        pendingPulses = keepPulses
        lock.unlock()

        for touch in touches {
            _ = s5l_iphone_touch(iphone, touch.phase, touch.x, touch.y)
        }
        for button in buttons {
            _ = s5l_iphone_button(iphone, button.button, button.pressed ? 1 : 0)
        }
        for button in dueReleases {
            _ = s5l_iphone_button(iphone, button, 0)
        }
    }

    @discardableResult
    private func publishFrame(_ iphone: OpaquePointer) -> Bool {
        var rgba = [UInt8](repeating: 0, count: Int(S5L_IPHONE_FRAME_WIDTH) * Int(S5L_IPHONE_FRAME_HEIGHT) * 4)
        var width: Int32 = 0
        var height: Int32 = 0
        let rc = rgba.withUnsafeMutableBytes { bytes -> Int32 in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return s5l_iphone_copy_rgba(iphone, base, bytes.count, &width, &height)
        }
        guard rc == 0, width > 0, height > 0 else { return false } // no frame while asleep
        lock.lock()
        lastFramePixels = rgba
        lastFrameWidth = Int(width)
        lastFrameHeight = Int(height)
        lock.unlock()

        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: Int(width),
                                  height: Int(height),
                                  bitsPerComponent: 8,
                                  bitsPerPixel: 32,
                                  bytesPerRow: Int(width) * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider,
                                  decode: nil,
                                  shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            return false
        }
        lock.lock()
        frameImage = image
        lock.unlock()
        return true
    }

    // MARK: Publishing

    private func publish(_ newState: IPhoneEngineState, status: String) {
        DispatchQueue.main.async {
            if self.state != newState {
                self.state = newState
            }
            self.statusLine = status
        }
    }

    private func publishStatus(_ status: String) {
        DispatchQueue.main.async {
            self.statusLine = status
        }
    }

    private func publishConsole(_ text: String) {
        DispatchQueue.main.async {
            if self.consoleText != text {
                self.consoleText = text
            }
        }
    }

    private func publishInstructions(_ count: UInt64) {
        DispatchQueue.main.async {
            if self.instructionCount != count {
                self.instructionCount = count
            }
        }
    }

    private func finishStopped() {
        saveThumbnail()
        DispatchQueue.main.async {
            self.state = .stopped
            self.statusLine = "Stopped"
        }
    }

    /// Writes the last real guest frame to the phone's Library thumbnail.
    /// The frame copy is kept in `lastFramePixels`; the PNG encode runs off the
    /// main thread and the Library row refreshes through the shared
    /// `.ePhoneThumbnailUpdated` notification, like the QEMU phones.
    private func saveThumbnail() {
        lock.lock()
        let pixels = lastFramePixels
        let width = lastFrameWidth
        let height = lastFrameHeight
        lock.unlock()
        guard let pixels = pixels, width > 0, height > 0 else { return }
        let destination = instance.snapshotThumbnailURL
        DispatchQueue.global(qos: .utility).async {
            let wrote = SnapshotThumbnail.write(pixels: pixels,
                                                width: width,
                                                height: height,
                                                bytesPerRow: width * 4,
                                                pixelFormat: 1,
                                                to: destination)
            guard wrote else { return }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .ePhoneThumbnailUpdated, object: nil)
            }
        }
    }

    private func finishWithFailure(_ message: String) {
        DispatchQueue.main.async {
            self.state = .failed(message)
            self.statusLine = "Stopped"
        }
    }

    private func cString(_ buffer: [CChar]) -> String {
        buffer.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
    }

    private func cStringCopy(_ pointer: UnsafePointer<CChar>?) -> String {
        guard let pointer = pointer else { return "" }
        return String(cString: pointer)
    }
}

// MARK: - Firmware installer

/// Downloads or imports Apple's iPhone 3G 3.1.3 (7E18) firmware, unpacks it
/// with the S5LBox importer, builds the writable root filesystem and returns a
/// ready VirtualPhoneInstance. All heavy work runs off the main thread.
final class IPhoneInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading
        case importing
        case preparing
        case finished
        case failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var stageText = ""
    @Published private(set) var errorMessage: String?
    @Published private(set) var createdInstance: VirtualPhoneInstance?

    var isBusy: Bool {
        phase == .downloading || phase == .importing || phase == .preparing
    }

    static let metadataURL = URL(string: "https://api.ipsw.me/v4/ipsw/iPhone1,2/7E18")!
    static let fallbackIPSWURL = URL(string: "https://secure-appldnld.apple.com/iPhone/061-7468.20100202.pbnrt/iPhone1,2_3.1.3_7E18_Restore.ipsw")!
    static let expectedSHA256 = "31eb8734ddf0a86d21a850e437028b902f2f085c81ccf3dd39471f1596438cf3"
    static let expectedBytes: Int64 = 239_139_281
    static let requiredFreeBytes: Int64 = 1_500_000_000
    static let requiredFreeText = "about 1.5 GB"

    private let lock = NSLock()
    private var cancellation: InstallCancellation?
    private var progressBox: InstallProgressBox?
    private var running = false

    deinit {
        cancellation?.cancel()
    }

    func cancel() {
        cancellation?.cancel()
    }

    /// Starts import of a user-selected IPSW (localIPSW != nil) or the Apple
    /// download. Call from the main thread.
    func start(name: String, localIPSW: URL? = nil) {
        guard !isBusy, phase != .finished else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "iPhone 3G" : trimmed

        let cancel = InstallCancellation()
        lock.lock()
        cancellation = cancel
        running = true
        lock.unlock()

        errorMessage = nil
        createdInstance = nil
        progress = 0
        phase = localIPSW == nil ? .downloading : .importing
        stageText = localIPSW == nil ? "Looking up Apple's iPhone OS 3.1.3 firmware…" : "Opening the firmware file…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runInstall(name: finalName, localIPSW: localIPSW, cancel: cancel)
        }
    }

    private func runInstall(name: String, localIPSW: URL?, cancel: InstallCancellation) {
        defer {
            lock.lock()
            running = false
            progressBox = nil
            lock.unlock()
        }

        let free = AppPaths.freeSpaceBytes()
        if free > 0 && free < Self.requiredFreeBytes {
            finish(.failed, error: "Not enough free space. The iPhone 3G setup needs \(Self.requiredFreeText) free, and this iPhone has \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)).")
            return
        }

        var downloadedIPSW: URL?

        defer {
            if let url = downloadedIPSW {
                try? FileManager.default.removeItem(at: url)
            }
            // The document picker's asCopy file lives in this app's tmp
            // folder. Remove only that copy, never a file the user keeps in
            // Files or Documents. Resolve symlinks because picker URLs often
            // use /private/var while NSTemporaryDirectory() starts with /var.
            if let local = localIPSW {
                let temporaryPrefix = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
                let prefix = temporaryPrefix.hasSuffix("/") ? temporaryPrefix : temporaryPrefix + "/"
                if local.resolvingSymlinksInPath().path.hasPrefix(prefix) {
                    try? FileManager.default.removeItem(at: local)
                }
            }
        }

        let ipswURL: URL
        if let local = localIPSW {
            ipswURL = local
        } else {
            updateMain(phase: .downloading, stage: "Contacting Apple's firmware list…", progress: 0.02)
            let source = Self.resolveSource(cancel: cancel)
            if cancel.isCancelled {
                finishCancelled()
                return
            }
            guard let remoteURL = source.url else {
                finish(.failed, error: "The iPhone 3G firmware download address could not be found. Check the internet connection and try again, or import an IPSW file.")
                return
            }
            updateMain(phase: .downloading, stage: "Downloading iPhone OS 3.1.3 from Apple…", progress: 0.04)
            let downloaded = DownloadBox.download(remoteURL, cancellation: cancel) { fraction, done, total in
                let sizeText: String
                if total > 0 {
                    sizeText = "\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
                } else {
                    sizeText = "\(Int(fraction * 100))%"
                }
                self.updateMain(phase: .downloading,
                                stage: "Downloading iPhone OS 3.1.3 from Apple… \(sizeText)",
                                progress: 0.04 + 0.31 * fraction)
            }
            switch downloaded {
            case .success(let url):
                downloadedIPSW = url
                ipswURL = url
            case .cancelled:
                finishCancelled()
                return
            case .failure(let message):
                finish(.failed, error: message)
                return
            }
        }

        if cancel.isCancelled {
            finishCancelled()
            return
        }

        let id = UUID()
        let directory = AppPaths.directory(for: id)
        let firmwareDir = directory.appendingPathComponent("firmware", isDirectory: true)
        let workDir = directory.appendingPathComponent("work", isDirectory: true)

        do {
            try AppPaths.ensureDirectory(firmwareDir)
            try AppPaths.ensureDirectory(workDir)
        } catch {
            finish(.failed, error: "The phone folder could not be created: \(error.localizedDescription)")
            return
        }

        if localIPSW == nil {
            updateMain(phase: .importing, stage: "Verifying the firmware checksum…", progress: 0.35)
        } else {
            updateMain(phase: .importing, stage: "Reading Apple's firmware archive…", progress: 0.35)
        }

        if downloadedIPSW != nil {
            let digest = try? Self.sha256Hex(of: ipswURL)
            if cancel.isCancelled {
                cleanup(directory)
                finishCancelled()
                return
            }
            guard digest == Self.expectedSHA256 else {
                cleanup(directory)
                finish(.failed, error: "The downloaded firmware did not match the expected checksum. Try the download again, or import an iPhone 3G 3.1.3 IPSW file.")
                return
            }
        }

        let box = InstallProgressBox { [weak self] stage, artefact, done, total in
            guard let self = self else { return }
            let step = total > 0 ? min(1.0, Double(done) / Double(total)) : 0
            let fraction = min(1.0, (Double(stage) + step) / 9.0)
            self.updateMain(phase: .importing,
                            stage: Self.importStageText(stage: stage, artefact: artefact),
                            progress: 0.35 + 0.40 * fraction)
        }
        lock.lock()
        progressBox = box
        lock.unlock()

        var detail = [CChar](repeating: 0, count: 1024)
        let progressPointer = Unmanaged.passUnretained(box).toOpaque()
        let cancelPointer = Unmanaged.passUnretained(cancel).toOpaque()
        let importRC = withExtendedLifetime(box) {
            s5l_iphone_import_ipsw(ipswURL.path,
                                   firmwareDir.path,
                                   workDir.path,
                                   iphoneImportProgressCallback,
                                   progressPointer,
                                   iphoneCancelCallback,
                                   cancelPointer,
                                   &detail,
                                   detail.count)
        }
        if cancel.isCancelled {
            cleanup(directory)
            finishCancelled()
            return
        }
        guard importRC == 0 else {
            let reason = Self.text(from: detail)
            cleanup(directory)
            finish(.failed, error: reason.isEmpty ? "The firmware could not be unpacked." : reason)
            return
        }

        if downloadedIPSW != nil {
            try? FileManager.default.removeItem(at: ipswURL)
            downloadedIPSW = nil
        }

        updateMain(phase: .preparing, stage: "Preparing the writable iPhone disk…", progress: 0.75)
        let copyBox = InstallProgressBox { [weak self] _, _, done, total in
            let fraction = total > 0 ? min(1.0, Double(done) / Double(total)) : 0
            self?.updateMain(phase: .preparing,
                             stage: "Preparing the writable iPhone disk… \(Int(fraction * 100))%",
                             progress: 0.75 + 0.24 * fraction)
        }
        lock.lock()
        progressBox = copyBox
        lock.unlock()

        let copyPointer = Unmanaged.passUnretained(copyBox).toOpaque()
        var provisionDetail = [CChar](repeating: 0, count: 1024)
        let provisionRC = withExtendedLifetime(copyBox) {
            s5l_iphone_provision(firmwareDir.path,
                                 workDir.path,
                                 iphoneCopyProgressCallback,
                                 copyPointer,
                                 iphoneCancelCallback,
                                 cancelPointer,
                                 &provisionDetail,
                                 provisionDetail.count)
        }
        if cancel.isCancelled {
            cleanup(directory)
            finishCancelled()
            return
        }
        guard provisionRC == 0 else {
            let reason = Self.text(from: provisionDetail)
            cleanup(directory)
            finish(.failed, error: reason.isEmpty ? "The writable disk could not be made." : reason)
            return
        }

        var probeDetail = [CChar](repeating: 0, count: 1024)
        let readiness = s5l_iphone_probe(firmwareDir.path, workDir.path, &probeDetail, probeDetail.count)
        guard readiness == S5L_IPHONE_READY else {
            let reason = Self.text(from: probeDetail)
            cleanup(directory)
            finish(.failed, error: reason.isEmpty ? "The iPhone firmware is incomplete after setup." : reason)
            return
        }

        let manifest = DeviceManifest(primaryDisk: "work/rootfs-work.img",
                                      userDataDisk: nil,
                                      snapshotDisk: nil,
                                      kernel: "firmware/kernel.macho",
                                      ramdisk: nil,
                                      bios: nil,
                                      guestProfile: "iphone3g",
                                      bootArguments: nil,
                                      machine: "s5l8900",
                                      cpu: "arm1176",
                                      extraQEMUArgs: [],
                                      displayWidth: 320,
                                      displayHeight: 480,
                                      notes: ["iPhone 3G running iPhone OS 3.1.3 (7E18) with the S5LBox S5L8900 engine.",
                                              "kernel.macho, devicetree.bin and rootfs.img in firmware/ come from Apple's 7E18 IPSW. work/rootfs-work.img is this phone's writable disk."],
                                      installedAt: Date())
        do {
            try manifest.save(to: directory)
        } catch {
            cleanup(directory)
            finish(.failed, error: "The phone manifest could not be saved: \(error.localizedDescription)")
            return
        }

        let diskPath = AppPaths.relativePath(for: workDir.appendingPathComponent("rootfs-work.img"))
        let snapshotPath = AppPaths.relativePath(for: directory.appendingPathComponent("snapshots", isDirectory: true))
        let instance = VirtualPhoneInstance(id: id,
                                            name: name,
                                            brand: .iphone,
                                            presetName: "iPhone 3G · iPhone OS 3.1.3 (7E18)",
                                            ramMB: 128,
                                            storageGB: 2,
                                            diskImagePath: diskPath,
                                            snapshotPath: snapshotPath,
                                            isProvisioned: true)
        // Write instance.json here as well, so a finished iPhone survives a
        // relaunch even when the view's library save is missed or fails. The
        // library sweep deletes folders that have manifest.json but no
        // instance.json, so this file must exist before setup reports success.
        do {
            let data = try JSONEncoder().encode(instance)
            try data.write(to: directory.appendingPathComponent("instance.json"), options: .atomic)
        } catch {
            cleanup(directory)
            finish(.failed, error: "The phone could not be saved: \(error.localizedDescription)")
            return
        }
        finish(.finished, instance: instance)
    }

    // MARK: Helpers

    /// Asks ipsw.me for the current Apple download URL. The wait is sliced so
    /// Cancel setup ends it at once instead of blocking for the full timeout.
    private static func resolveSource(cancel: InstallCancellation) -> (url: URL?, sha256: String?, size: Int64?) {
        // ipsw.me gives the current Apple download URL and checksum. If it is
        // unreachable, fall back to the known 7E18 Apple URL and checksum.
        let semaphore = DispatchSemaphore(value: 0)
        let stateLock = NSLock()
        var resolved: URL?
        var task: URLSessionDataTask?
        task = URLSession.shared.dataTask(with: metadataURL) { data, response, _ in
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let urlString = json["url"] as? String,
               let url = URL(string: urlString) {
                stateLock.lock()
                resolved = url
                stateLock.unlock()
            }
            semaphore.signal()
        }
        task?.resume()
        let deadline = Date().addingTimeInterval(12)
        var finished = false
        while !finished {
            if semaphore.wait(timeout: .now() + 0.1) == .success {
                finished = true
                break
            }
            if cancel.isCancelled {
                task?.cancel()
                return (nil, expectedSHA256, expectedBytes)
            }
            if Date() >= deadline {
                break
            }
        }
        task?.cancel()
        stateLock.lock()
        let found = resolved
        stateLock.unlock()
        return (found ?? fallbackIPSWURL, expectedSHA256, expectedBytes)
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1 << 20) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func importStageText(stage: Int32, artefact: Int32) -> String {
        switch Int(stage) {
        case 0: return "Opening the firmware archive…"
        case 1: return "Reading Apple's restore manifest…"
        case 2: return "Finding the kernel, device tree and root filesystem…"
        case 3: return "Extracting files…"
        case 4: return "Decrypting the firmware…"
        case 5: return "Decompressing the kernel…"
        case 6: return artefact == Int32(S5L_IPHONE_ARTEFACT_ROOTFS) ? "Expanding the root filesystem image…" : "Expanding the firmware…"
        case 7: return "Verifying the unpacked files…"
        default: return "Finishing the firmware import…"
        }
    }

    private static func text(from buffer: [CChar]) -> String {
        buffer.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
    }

    private func cleanup(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func updateMain(phase: Phase?, stage: String?, progress: Double?) {
        DispatchQueue.main.async {
            guard !(self.cancellation?.isCancelled ?? false) || phase == nil else { return }
            if let phase = phase { self.phase = phase }
            if let stage = stage { self.stageText = stage }
            if let progress = progress { self.progress = min(max(progress, 0), 1) }
        }
    }

    private func finish(_ phase: Phase, instance: VirtualPhoneInstance? = nil, error: String? = nil) {
        DispatchQueue.main.async {
            self.phase = phase
            if let instance = instance {
                self.createdInstance = instance
                self.progress = 1
                self.stageText = "iPhone OS is ready."
                self.errorMessage = nil
            }
            if let error = error {
                self.errorMessage = error
                self.stageText = ""
                self.progress = 0
            }
        }
    }

    private func finishCancelled() {
        DispatchQueue.main.async {
            self.phase = .idle
            self.progress = 0
            self.stageText = ""
            self.errorMessage = nil
            self.createdInstance = nil
        }
    }
}

// MARK: - Cancellation and progress boxes

final class InstallCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionTask?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }

    func attach(_ newTask: URLSessionTask) {
        lock.lock()
        task = newTask
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            newTask.cancel()
        }
    }

    func detach() {
        lock.lock()
        task = nil
        lock.unlock()
    }
}

private final class InstallProgressBox {
    let handler: (Int32, Int32, UInt64, UInt64) -> Void
    private var lastStage: Int32 = -1
    private var lastStamp: UInt64 = 0

    init(handler: @escaping (Int32, Int32, UInt64, UInt64) -> Void) {
        self.handler = handler
    }

    func report(stage: Int32, artefact: Int32, done: UInt64, total: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        let isLast = Int(stage) == 8
        if stage != lastStage || isLast || now &- lastStamp >= 150_000_000 {
            lastStage = stage
            lastStamp = now
            handler(stage, artefact, done, total)
        }
    }
}

private func iphoneImportProgressCallback(_ ctx: UnsafeMutableRawPointer?,
                                          _ stage: Int32,
                                          _ artefact: Int32,
                                          _ done: UInt64,
                                          _ total: UInt64) {
    guard let ctx = ctx else { return }
    let box = Unmanaged<InstallProgressBox>.fromOpaque(ctx).takeUnretainedValue()
    box.report(stage: stage, artefact: artefact, done: done, total: total)
}

private func iphoneCopyProgressCallback(_ ctx: UnsafeMutableRawPointer?,
                                        _ done: UInt64,
                                        _ total: UInt64) {
    guard let ctx = ctx else { return }
    let box = Unmanaged<InstallProgressBox>.fromOpaque(ctx).takeUnretainedValue()
    box.report(stage: 3, artefact: 2, done: done, total: total)
}

private func iphoneCancelCallback(_ ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx = ctx else { return 0 }
    let box = Unmanaged<InstallCancellation>.fromOpaque(ctx).takeUnretainedValue()
    return box.isCancelled ? 1 : 0
}

/// Cancel callback for the first-boot rootfs copy: returns 1 once Power Off
/// or a closed screen asked the running worker to stop.
private func iphoneEngineStopCallback(_ ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx = ctx else { return 0 }
    let engine = Unmanaged<IPhoneEngineManager>.fromOpaque(ctx).takeUnretainedValue()
    return engine.shouldStop ? 1 : 0
}

// MARK: - Download helper

private enum DownloadBox {
    enum Outcome {
        case success(URL)
        case cancelled
        case failure(String)
    }

    static func download(_ url: URL,
                         cancellation: InstallCancellation,
                         onProgress: @escaping (Double, Int64, Int64) -> Void) -> Outcome {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("ephone-iphone3g-\(UUID().uuidString).ipsw")
        let semaphore = DispatchSemaphore(value: 0)
        let stateLock = NSLock()
        var outcome: Outcome = .failure("The download did not finish.")
        var savedURL: URL?

        let task = URLSession.shared.downloadTask(with: url) { tempURL, response, error in
            defer {
                if let saved = savedURL, case .failure = outcome {
                    try? FileManager.default.removeItem(at: saved)
                }
                semaphore.signal()
            }
            if cancellation.isCancelled {
                outcome = .cancelled
                return
            }
            if let error = error {
                if (error as NSError).code == NSURLErrorCancelled {
                    outcome = .cancelled
                } else {
                    outcome = .failure("The download failed: \(error.localizedDescription)")
                }
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                outcome = .failure("Apple's firmware server answered with error \(http.statusCode).")
                return
            }
            guard let tempURL = tempURL else {
                outcome = .failure("The firmware download produced no file.")
                return
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                savedURL = destination
                outcome = .success(destination)
            } catch {
                outcome = .failure("The firmware file could not be saved: \(error.localizedDescription)")
            }
        }
        cancellation.attach(task)
        task.resume()

        while semaphore.wait(timeout: .now() + 0.25) == .timedOut {
            if cancellation.isCancelled {
                task.cancel()
                continue
            }
            let fraction = task.progress.fractionCompleted
            let done = task.countOfBytesReceived > 0 ? task.countOfBytesReceived : Int64(task.progress.completedUnitCount)
            let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : Int64(task.progress.totalUnitCount)
            onProgress(min(max(fraction, 0), 1), done, max(total, 0))
        }
        cancellation.detach()

        stateLock.lock()
        let final = outcome
        stateLock.unlock()
        if case .cancelled = final {
            try? FileManager.default.removeItem(at: destination)
        }
        return final
    }
}
