//
//  QEMUEngineManager.swift
//  ePhone
//
//  Owns the QEMU core for one virtual phone: JIT probing, argument building,
//  boot control, touch / key injection, thumbnails and live statistics.
//

import Foundation
import UIKit
import CoreGraphics

/// Hardware keys drawn by the bezels.
enum HardwareButton: String, CaseIterable {
    case home
    case back
    case search
    case power
    case volumeUp
    case volumeDown

    /// Linux input-event key code passed to the QEMU core.
    var linuxKeyCode: Int32 {
        switch self {
        case .home: return 102
        case .back: return 158
        case .search: return 217
        case .power: return 116
        case .volumeUp: return 115
        case .volumeDown: return 114
        }
    }

    /// Title used by the HUD and the bezel hints.
    var title: String {
        switch self {
        case .home: return "Home"
        case .back: return "Back"
        case .search: return "Search"
        case .power: return "Power"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        }
    }
}

/// A touch phase sent from the display view.
enum TouchPhase {
    case began
    case moved
    case ended
}

final class QEMUEngineManager: ObservableObject {

    enum EngineState: Equatable {
        case idle
        case preparing
        case booting
        case running
        case stopping
        case stopped
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "Idle"
            case .preparing: return "Preparing"
            case .booting: return "Booting"
            case .running: return "Running"
            case .stopping: return "Stopping"
            case .stopped: return "Stopped"
            case .failed: return "Stopped"
            }
        }

        var isActive: Bool {
            switch self {
            case .preparing, .booting, .running, .stopping:
                return true
            default:
                return false
            }
        }

        var errorText: String? {
            if case let .failed(message) = self {
                return message
            }
            return nil
        }
    }

    // MARK: - Published state

    @Published private(set) var state: EngineState = .idle
    @Published private(set) var jitStatus: JITStatus = JITDetector.current()
    @Published private(set) var fps: Double = 0
    @Published private(set) var ramUsageMB: Int = SystemMetrics.residentMemoryMB()
    @Published private(set) var displaySize: CGSize
    @Published private(set) var hasFramebuffer = false
    @Published private(set) var logLines: [String] = []
    @Published private(set) var coreReport: QEMUCoreReport
    @Published var isHUDVisible = true

    let instance: VirtualPhoneInstance
    let manifest: DeviceManifest

    /// True for the OpenHarmony preset. The installer writes this profile
    /// name into the manifest so the argument builder does not sniff the
    /// kernel command line.
    var isOpenHarmony: Bool { manifest.guestProfile == "openharmony" }

    /// True for the project's own QuantumOS image. Its manifest requests the
    /// QuantumOS boot profile.
    var isQuantumOS: Bool { manifest.guestProfile == "quantumos" || instance.brand == .quantumOS }

    /// True for the x86 Windows 10 Mobile guest. This selects the x86 core,
    /// the q35 machine and the IDE/VGA device set.
    var isWindowsX86: Bool { manifest.usesWindowsX86 }

    /// True for the generic x86 VM profile (LuneOS, BlackBerry 10, Ubuntu Touch).
    var isX86VM: Bool { manifest.usesX86VM }

    /// Guest architecture this phone needs, read from the manifest on disk so
    /// a changed profile is seen on the next boot. x86 Windows uses the x86
    /// core.
    var guestArchitecture: PhoneArchitecture {
        let current = DeviceManifest.load(from: instance.directoryURL) ?? manifest
        return current.resolvedArchitecture(for: instance.brand)
    }

    private var frameCounter = 0
    private var statsDate = Date()
    private var statsTimer: Timer?
    private var bootWatchdog: DispatchWorkItem?
    private var lastLoggedFrameSize: CGSize = .zero
    /// Last real guest frame copied on the main thread. Used for the Library
    /// thumbnail when the guest powers itself off before Power Off is tapped.
    private var lastGoodFrame: (pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int, pixelFormat: Int32)?
    /// Input events go to QEMU on their own serial queue. Touch and key calls
    /// take QEMU's big lock, so they must never block the main thread.
    private let inputQueue = DispatchQueue(label: "ephone.qemu.input")
    /// Streams QEMU's WAV audio output file to the iPhone speakers.
    private let audioStream = QEMUAudioStream()
    /// WAV file QEMU writes sound to for the current boot. Set on the control
    /// queue while the arguments are built.
    private var audioWavPath: String?
    /// UNIX socket for QEMU's monitor (HMP). The Paste iPhone clipboard
    /// tool sends sendkey commands through it. Nil when the temp path is too
    /// long for a UNIX socket (for example on the iOS Simulator).
    private let monitorPath: String? = QEMUEngineManager.makeMonitorPath()
    /// Path of the phone's monitor socket, or nil when it has none.
    var monitorSocketPath: String? { monitorPath }
    /// Serialises core preparation and stop, so a stop can never pass a
    /// start that is still in progress.
    private let controlQueue = DispatchQueue(label: "ephone.qemu.control")
    /// Guards `bootGeneration`, which the main thread bumps and the control
    /// queue reads (never with main.sync: the main thread may be waiting for
    /// the core bridge lock).
    private let generationLock = NSLock()
    /// Bumped by boot() and powerOff(). A preparation that belongs to an older
    /// value must not start or publish state.
    private var bootGeneration = 0
    /// Invalidates a pending boot wait when the screen closes or Power off is
    /// tapped, so a delayed boot never starts on an abandoned screen.
    private var bootRequestToken = 0

    /// True when the preparation still belongs to the current boot request.
    private func isCurrentBoot(_ generation: Int) -> Bool {
        generationLock.lock()
        let current = (bootGeneration == generation)
        generationLock.unlock()
        return current
    }

    private func bumpGeneration() -> Int {
        generationLock.lock()
        bootGeneration += 1
        let value = bootGeneration
        generationLock.unlock()
        return value
    }

    private var currentGeneration: Int {
        generationLock.lock()
        let value = bootGeneration
        generationLock.unlock()
        return value
    }

    // MARK: - Init

    init(instance: VirtualPhoneInstance) {
        self.instance = instance
        let initialManifest = DeviceManifest.load(from: instance.directoryURL) ?? DeviceManifest.placeholder(for: instance.brand)
        self.manifest = initialManifest
        let manifestWidth = initialManifest.displayWidth > 0 ? CGFloat(initialManifest.displayWidth) : 0
        let manifestHeight = initialManifest.displayHeight > 0 ? CGFloat(initialManifest.displayHeight) : 0
        if manifestWidth > 0, manifestHeight > 0 {
            self.displaySize = CGSize(width: manifestWidth, height: manifestHeight)
        } else {
            self.displaySize = instance.brand.defaultDisplaySize
        }
        self.jitStatus = JITDetector.current()
        self.coreReport = QEMUCoreSupport.report(for: instance.brand,
                                                architecture: initialManifest.resolvedArchitecture(for: instance.brand))

        self.statsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.ramUsageMB = SystemMetrics.residentMemoryMB()
            self.checkCoreLiveness()
        }
        appendLog("JIT probe: \(jitStatus.summary)")
    }

    deinit {
        statsTimer?.invalidate()
        bootWatchdog?.cancel()
        audioStream.stop()
    }

    // MARK: - Boot control

    /// Loads the matching QEMU core and starts the machine.
    func boot() {
        bootWatchdog?.cancel()
        bootWatchdog = nil
        bootRequestToken += 1
        boot(waitAttempts: 0, token: bootRequestToken)
    }

    /// Waits briefly for an earlier machine to finish its stop, then starts.
    /// Closing the emulator screen queues an asynchronous stop, so opening the
    /// same phone again right away can arrive while the old core is shutting
    /// down. A failed wait is still reported after about six seconds.
    private func boot(waitAttempts: Int, token: Int) {
        guard token == bootRequestToken, !state.isActive else { return }
        if ephone_qemu_is_running() == 1 {
            guard waitAttempts < 40 else {
                let reason = "The previous QEMU machine is still running. Wait for it to stop, or close ePhone completely from the app switcher and open it again."
                state = .failed(reason)
                appendLog("Boot blocked: a QEMU machine is still running.")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.boot(waitAttempts: waitAttempts + 1, token: token)
            }
            return
        }
        guard instance.brand.hasShippedCore else {
            let reason = instance.brand.coreUnavailableReason
                ?? "This build has no core for \(instance.brand.displayName)."
            state = .failed(reason)
            appendLog("Boot blocked: \(reason)")
            return
        }

        let generation = bumpGeneration()
        state = .preparing
        ephone_qemu_reset_jit_probe()
        jitStatus = JITDetector.current()
        coreReport = QEMUCoreSupport.report(for: instance.brand, architecture: guestArchitecture)
        appendLog("Preparing \(instance.brand.displayName) · \(manifest.machine)")

        controlQueue.async { [weak self] in
            self?.prepareAndStart(generation: generation)
        }
    }

    /// Checks the files and boot source QEMU needs before a core is loaded.
    /// A bad or firmware-files manifest gets a clear card message instead of a
    /// QEMU start error.
    private func validateBootConfiguration(manifest current: DeviceManifest, directory: URL) throws {
        let profile = current.guestProfile
        if profile == "plainfiles" {
            throw EngineError.plainFilesOnly
        }

        func requireFile(_ name: String?, label: String) throws -> URL? {
            guard let name = name, !name.isEmpty else { return nil }
            guard let url = current.url(for: name, directory: directory) else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw EngineError.missingFile(label, name)
            }
            guard !isDirectory.boolValue else {
                throw EngineError.notAFile(label, name)
            }
            return url
        }

        let isX86Guest = current.usesX86Guest
        let quantum = profile == "quantumos" || instance.brand == .quantumOS

        let primary = try requireFile(current.primaryDisk, label: "Primary disk")
        let kernel = try requireFile(current.kernel, label: "Kernel")
        _ = try requireFile(current.ramdisk, label: "Initrd")
        _ = try requireFile(current.userDataDisk, label: "Data disk")
        let bios: URL?
        if quantum {
            bios = nil
        } else {
            bios = try requireFile(current.bios, label: "UEFI firmware")
        }
        if bios != nil {
            _ = try requireFile(current.firmwareVars, label: "UEFI variables")
        }

        if isX86Guest {
            guard primary != nil else {
                throw EngineError.missingDisk(current.primaryDisk ?? "disk image")
            }
            guard x86BIOSDirectory(videoDevice: current.videoDevice) != nil else {
                throw EngineError.biosMissing
            }
            return
        }
        // A GSI or an extra disk named in the manifest must exist. Skipping a
        // missing disk silently would boot the wrong device layout.
        _ = try requireFile(current.gsiDisk, label: "System image")
        for disk in current.extraDisks ?? [] {
            _ = try requireFile(disk.file, label: "Extra disk")
        }
        if kernel == nil && bios == nil {
            throw EngineError.noBootSource
        }
    }

    private func prepareAndStart(generation: Int) {
        let directory = instance.directoryURL
        // A new boot never keeps sound from an earlier machine.
        audioStream.stop()
        audioWavPath = nil

        do {
            try AppPaths.ensureDirectory(directory)
            // Read the manifest from disk so a GSI added after this screen
            // opened is attached on the next boot.
            let currentManifest = DeviceManifest.load(from: directory) ?? manifest
            try validateBootConfiguration(manifest: currentManifest, directory: directory)
            // The screen may have closed while the files were checked. Do
            // not load or start a core for an abandoned boot.
            guard isCurrentBoot(generation) else { return }

            // Hold the core bridge from load to start, so a Core Setup test
            // cannot load another core in between.
            QEMUCoreSupport.lockCoreBridge()
            defer { QEMUCoreSupport.unlockCoreBridge() }
            let architecture = currentManifest.resolvedArchitecture(for: instance.brand)
            let binaryName = architecture.qemuBinaryName
            let coreResult = QEMUCoreSupport.loadCore(for: instance.brand, architecture: architecture)
            guard coreResult.success else {
                throw EngineError.coreMissing(coreResult.message)
            }

            let corePath = String(cString: ephone_qemu_core_path())
            appendLog("Loaded \(corePath.isEmpty ? binaryName : (corePath as NSString).lastPathComponent)")
            if coreResult.message != "QEMU core loaded." {
                appendLog(coreResult.message)
            }

            let framebufferAvailable = ephone_qemu_has_framebuffer() == 1
            DispatchQueue.main.async { [weak self] in
                self?.hasFramebuffer = framebufferAvailable
            }
            let arguments = buildArguments(manifest: currentManifest)
            if currentManifest.usesX86Guest, x86BIOSDirectory(videoDevice: currentManifest.videoDevice) == nil {
                throw EngineError.biosMissing
            }
            appendLog("QEMU \(arguments.joined(separator: " "))")
            // Check again right before the core starts, so a stop request
            // during preparation never starts a machine it must then kill.
            guard isCurrentBoot(generation) else { return }

            let result = startCore(with: arguments)
            guard result == 0 else {
                audioWavPath = nil
                throw EngineError.startFailed(result, String(cString: ephone_qemu_last_error()))
            }
            appendLog("QEMU core started.")
            // Sound is on when the arguments point QEMU at a WAV file.
            if let wavPath = audioWavPath {
                audioStream.start(wavPath: wavPath)
                appendLog("Sound is on.")
            } else {
                appendLog("Sound is off.")
            }

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard self.currentGeneration == generation else {
                    // The screen closed, the user tapped Power off or a newer
                    // boot replaced this one while the core was starting.
                    // powerOff() already queued the stop for this machine on
                    // the control queue; leave the newer state alone.
                    return
                }
                self.state = .booting
                self.scheduleBootWatchdog(generation: generation)
            }
        } catch {
            let message = error.localizedDescription
            appendLog("Boot failed: \(message)")
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.currentGeneration == generation else { return }
                self.state = .failed(message)
            }
        }
    }

    private func startCore(with arguments: [String]) -> Int32 {
        let commandLine = arguments.joined(separator: "\n")
        return commandLine.withCString { ephone_qemu_start_lines($0) }
    }

    private func scheduleBootWatchdog(generation: Int) {
        bootWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.currentGeneration == generation else { return }
            if ephone_qemu_is_running() == 1 {
                if self.state == .booting {
                    self.state = .running
                    self.appendLog("Guest is running.")
                }
            } else if self.state == .stopping {
                self.audioStream.stop()
                self.fps = 0
                self.state = .stopped
            } else if self.state.isActive {
                self.audioStream.stop()
                self.saveThumbnail()
                if ephone_qemu_last_exit_clean() == 1 {
                    self.fps = 0
                    self.state = .stopped
                    self.appendLog("Guest powered off.")
                } else {
                    let message = String(cString: ephone_qemu_last_error())
                    self.state = .failed(message.isEmpty ? "The QEMU core stopped during boot." : message)
                    self.appendLog("QEMU stopped: \(message)")
                }
            }
        }
        bootWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Asks QEMU to quit. Also stops a core that is still running after the
    /// UI already showed a failed state, so a later Boot never meets a busy
    /// core.
    func powerOff() {
        bootWatchdog?.cancel()
        bootWatchdog = nil
        _ = bumpGeneration()
        bootRequestToken += 1
        // Stop the speakers at once; the stream is safe to stop from here.
        audioStream.stop()
        let coreRunning = ephone_qemu_is_running() == 1
        if coreRunning {
            // Keep the last real screen for the Library row before stopping.
            saveThumbnail()
        }
        guard state.isActive || coreRunning else {
            state = .stopped
            return
        }
        state = .stopping
        appendLog("Powering off...")

        controlQueue.async { [weak self] in
            ephone_qemu_stop()
            let stillRunning = ephone_qemu_is_running() == 1
            DispatchQueue.main.async {
                guard let self = self, self.state == .stopping else { return }
                if stillRunning {
                    // A slow qemu_init() can outlast the 3 second stop wait.
                    // Keep Stopping and let the core finish its pending quit.
                    self.appendLog("QEMU is finishing start-up; waiting for it to stop.")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                        guard let self = self, self.state == .stopping else { return }
                        self.fps = 0
                        if ephone_qemu_is_running() == 1 {
                            self.state = .failed("The QEMU core did not stop. Close ePhone completely from the app switcher and open it again.")
                            self.appendLog("QEMU did not stop within 11 seconds.")
                        } else {
                            self.state = .stopped
                        }
                    }
                } else {
                    self.state = .stopped
                    self.fps = 0
                }
            }
        }
    }

    /// Watches the QEMU thread while the screen shows a live machine. The
    /// boot watchdog runs only once, so a later guest power-off or core exit
    /// must also clear the running state.
    private func checkCoreLiveness() {
        guard state == .running || state == .booting || state == .stopping else { return }
        if ephone_qemu_is_running() == 1 { return }
        // The core is gone: stop the sound stream before the state changes.
        audioStream.stop()
        if state == .stopping {
            state = .stopped
            fps = 0
            return
        }
        // The guest powered itself off (or the core exited). Save the last
        // copied frame before the core stops handing out frames.
        saveThumbnail()
        fps = 0
        if ephone_qemu_last_exit_clean() == 1 {
            state = .stopped
            appendLog("Guest powered off.")
        } else {
            let message = String(cString: ephone_qemu_last_error())
            state = .failed(message.isEmpty ? "The QEMU core stopped." : message)
            appendLog("QEMU stopped: \(message)")
        }
    }

    // MARK: - Argument builder

    /// Builds the full QEMU command line for this device from the manifest on
    /// disk, so a GSI added after this screen opened is attached on the next
    /// boot.
    func buildArguments() -> [String] {
        buildArguments(manifest: DeviceManifest.load(from: instance.directoryURL) ?? manifest)
    }

    /// Builds the command line from one manifest. The boot path passes the
    /// same manifest it validated, so the core and the arguments always agree.
    private func buildArguments(manifest: DeviceManifest) -> [String] {
        let directory = instance.directoryURL
        // OpenHarmony's boot profile carries its own kernel command line.
        let isOpenHarmony = manifest.guestProfile == "openharmony"
        let isQuantumOS = manifest.guestProfile == "quantumos" || instance.brand == .quantumOS
        let isWindowsX86 = manifest.usesWindowsX86
        let isX86VM = manifest.usesX86VM
        let isX86Guest = manifest.usesX86Guest
        var arguments: [String] = []

        arguments += ["-name", "ePhone-\(sanitizedQEMUName(instance.name))"]
        // Legacy ARM32 Windows Phone installs from older builds may predate
        // the machine fix. Force the working machine and CPU for this path
        // instead of trusting them; current installs are x86 and use the
        // manifest as written.
        let machine = instance.brand == .windowsPhone && !isWindowsX86 ? "virt,highmem=false" : manifest.machine
        let cpu = instance.brand == .windowsPhone && !isWindowsX86 ? "cortex-a15" : manifest.cpu
        arguments += ["-M", machine]
        arguments += ["-cpu", cpu]
        let usesAndroidVM = instance.brand.isAndroidFamily && manifest.firmwareVars != nil
        // One resolver gives the VM memory and cores, so the argument builder,
        // the bottom bar and the library card agree. A 32-bit Windows guest
        // cannot use more than 4 GB, and a GSI gets up to 4 GB and 8 cores
        // from the memory headroom iOS reports for this app.
        let resources = GuestResources.resolve(for: instance, manifest: manifest)
        arguments += ["-m", "\(resources.ramMB)"]
        arguments += ["-smp", "\(resources.cpuCount)"]
        // The interpreter core has no JIT backend, so multi-threaded TCG is not
        // available there. The JIT core uses MTTCG when JIT is active.
        // tb-size comes from ephone_qemu_jit_tb_size_mb(), which is also the
        // size of the prewarmed JIT region.
        let interpreterCore = ephone_qemu_interpreter_core() == 1
        let jitActive = jitStatus.isActive || JITDetector.current().isActive
        if interpreterCore || !jitActive {
            arguments += ["-accel", "tcg,thread=single"]
        } else {
            let tbSizeMB = Int(ephone_qemu_jit_tb_size_mb())
            arguments += ["-accel", "tcg,thread=multi,tb-size=\(tbSizeMB)"]
        }
        arguments += ["-display", "none"]
        if isWindowsX86 {
            // The 14393 emulator image was built in August 2016. Keep its
            // clock near that date, as in the PC boot test.
            arguments += ["-rtc", "base=2016-08-16"]
        } else if instance.brand == .windowsPhone {
            // The legacy ARM32 Windows 10 Mobile build 15035 has expired
            // certificates. The date the BetaArchive recipe uses keeps its
            // boot loader happy.
            arguments += ["-rtc", "base=2017-02-11,clock=vm"]
        } else if isOpenHarmony {
            // Same clock as the upstream OpenHarmony QEMU profile.
            arguments += ["-rtc", "base=localtime,clock=host"]
        } else {
            arguments += ["-rtc", "base=utc"]
        }
        // The bundled QEMU core has no iPhone audio output driver. With sound
        // on, QEMU writes PCM to a WAV file in the temp folder and
        // QEMUAudioStream plays that file live on the iPhone speakers. The
        // iPhone tile never uses QEMU. A comma in the path would break QEMU's
        // option parser, so makeAudioWavPath() rejects it.
        let soundEnabled = (UserDefaults.standard.object(forKey: AppPreferences.soundEnabledKey) as? Bool ?? true)
            && instance.brand != .iphone
        let audioWav = soundEnabled ? makeAudioWavPath() : nil
        audioWavPath = audioWav
        if let audioWav = audioWav {
            arguments += ["-audiodev", "wav,id=audio0,path=\(audioWav)"]
        } else {
            arguments += ["-audiodev", "none,id=audio0"]
        }
        // The bundled core exports no monitor hook, so the QEMU monitor (HMP)
        // listens on a UNIX socket instead. Only Paste iPhone clipboard uses
        // it: it sends sendkey commands. QEMU does not wait for a client and
        // a stale socket file from an earlier boot is removed first.
        if instance.brand != .iphone, let monitorPath = monitorPath {
            try? FileManager.default.removeItem(atPath: monitorPath)
            arguments += ["-chardev", "socket,id=ephonemon,path=\(monitorPath),server=on,wait=off"]
            arguments += ["-mon", "chardev=ephonemon,mode=readline"]
        }

        if instance.brand != .iphone {
            let serialLog = directory.appendingPathComponent("serial.log").path
            arguments += ["-serial", "file:\(serialLog)"]
        }

        // Xubit / QuantumOS boots its own kernel directly. Never load UEFI
        // firmware for it, even when an older manifest still names the file.
        let bios = isQuantumOS ? nil : manifest.url(for: manifest.bios, directory: directory)
        let vars = manifest.url(for: manifest.firmwareVars, directory: directory)
        if let bios = bios, let vars = vars {
            // A guest with a writable UEFI variable store uses both pflash
            // banks: the code read-only in bank 0 and the variables in bank 1.
            // This is the layout the ready Android image was built with. Do
            // not mix it with -bios, which also claims bank 0.
            arguments += ["-drive", "if=pflash,unit=0,format=\(flashFormat(for: bios)),readonly=on,file=\(bios.path)"]
            arguments += ["-drive", "if=pflash,unit=1,format=\(flashFormat(for: vars)),file=\(vars.path)"]
        } else if let bios = bios {
            arguments += ["-bios", bios.path]
        }
        if let kernel = manifest.url(for: manifest.kernel, directory: directory) {
            arguments += ["-kernel", kernel.path]
        }
        if let ramdisk = manifest.url(for: manifest.ramdisk, directory: directory) {
            arguments += ["-initrd", ramdisk.path]
        }

        let extra = sanitizedExtraArguments(manifest.extraQEMUArgs)
        arguments += extra

        let extraHasAppend = extra.contains("-append")
        if !extraHasAppend, let bootArguments = manifest.bootArguments, !bootArguments.isEmpty {
            arguments += ["-append", bootArguments]
        }

        // UEFI guests use a PCI virtio disk. Imported Linux disks also use the
        // PCI disk, including older direct-boot ones: a Linux guest expects
        // virtio-pci, not virtio-mmio. Android keeps the MMIO disk. QuantumOS
        // boots directly with no firmware and uses the PCI disk too: its
        // initramfs carries the virtio-pci modules, not virtio-mmio.
        let diskDevice = (manifest.bios == nil && !isQuantumOS && instance.brand != .linux) ? "virtio-blk-device" : "virtio-blk-pci"
        // Linux identifies its two disks by serial, not by vda/vdb order.
        // The serial belongs on the virtio device, not on the raw drive.
        let primarySerial: String
        if instance.brand == .linux {
            primarySerial = ",serial=ephone-root"
        } else if isOpenHarmony {
            primarySerial = ",serial=updater"
        } else {
            primarySerial = ""
        }
        let userDataSerial = instance.brand == .linux ? ",serial=ephone-data" : ""

        let primary = manifest.url(for: manifest.primaryDisk, directory: directory)
        if let primary = primary {
            let format = diskFormat(for: primary)
            if isX86Guest {
                // x86 guests use an IDE disk: Windows 10 Mobile has no virtio
                // driver, and the LuneOS, BlackBerry 10 and Ubuntu Touch
                // images expect a PC disk controller.
                arguments += ["-drive", "file=\(primary.path),format=\(format),if=ide,index=0,media=disk"]
            } else {
                arguments += ["-drive", "file=\(primary.path),format=\(format),if=none,id=primary,media=disk"]
                arguments += ["-device", "\(diskDevice),drive=primary,bootindex=0\(primarySerial)"]
            }
        }

        if !isX86Guest, let userData = manifest.url(for: manifest.userDataDisk, directory: directory) {
            arguments += ["-drive", "file=\(userData.path),format=qcow2,if=none,id=userdata,media=disk"]
            arguments += ["-device", "\(diskDevice),drive=userdata,bootindex=1\(userDataSerial)"]
        }

        // A raw ARM64 GSI goes on the third virtio disk. The LineageOS VM
        // boots from vda, keeps its data on vdb, and offers the GSI on vdc
        // from its own boot menu. No bootindex: vdc is not a boot disk.
        if let gsi = manifest.url(for: manifest.gsiDisk, directory: directory),
           FileManager.default.fileExists(atPath: gsi.path) {
            arguments += ["-drive", "file=\(gsi.path),format=raw,if=none,id=vdc,media=disk"]
            arguments += ["-device", "\(diskDevice),drive=vdc"]
        }

        // Extra raw disks with fixed serials, in manifest order. OpenHarmony
        // uses five here after the primary updater disk; the attach order
        // decides the /dev/block/vd* names in its kernel command line.
        if !isX86Guest {
            for (index, disk) in (manifest.extraDisks ?? []).enumerated() {
                guard let url = manifest.url(for: disk.file, directory: directory),
                      FileManager.default.fileExists(atPath: url.path) else { continue }
                let driveID = "extra\(index)"
                var drive = "file=\(url.path),format=\(diskFormat(for: url)),if=none,id=\(driveID),media=disk"
                if disk.readOnly {
                    drive += ",readonly=on"
                }
                arguments += ["-drive", drive]
                let serial = disk.serial.replacingOccurrences(of: ",", with: "_")
                arguments += ["-device", "\(diskDevice),drive=\(driveID),serial=\(serial)"]
            }
        }

        if isOpenHarmony {
            // The upstream boot profile uses a virtio network device and
            // virtio-net-device is the cheapest NIC for the interpreter.
            arguments += ["-netdev", "user,id=net0"]
            arguments += ["-device", "virtio-net-device,netdev=net0"]
        }

        if instance.brand == .linux && !isX86VM {
            // Linux guests want entropy early, and a user-mode network card
            // lets the terminal use apt and fetch packages. The guest address
            // is 10.0.2.15 and the host is 10.0.2.2; no port is forwarded to
            // the guest.
            arguments += ["-device", "virtio-rng-pci"]
            arguments += ["-netdev", "user,id=net0"]
            arguments += ["-device", "virtio-net-pci,netdev=net0"]
        }

        if isQuantumOS {
            // QuantumOS v1 is offline: one entropy device and no NIC.
            arguments += ["-device", "virtio-rng-pci"]
            arguments += ["-nic", "none"]
        }

        if usesAndroidVM {
            // The LineageOS image expects USB input, a VirtIO network card
            // and an entropy device. Android has no VirtIO input driver.
            arguments += ["-device", "virtio-rng-pci"]
            arguments += ["-netdev", "user,id=net0"]
            arguments += ["-device", "virtio-net-pci,netdev=net0"]
            arguments += ["-device", "qemu-xhci,id=usb-bus"]
            arguments += ["-device", "usb-tablet,bus=usb-bus.0"]
            arguments += ["-device", "usb-kbd,bus=usb-bus.0"]
        }

        if isWindowsX86 {
            // The x86 Windows 10 Mobile recipe from the PC boot test: q35,
            // std VGA, USB tablet/keyboard and an e1000 NIC. SeaBIOS, the VGA
            // ROM and the NIC option ROM come from the pcbios folder via -L.
            arguments += ["-vga", "std"]
            arguments += ["-usb"]
            arguments += ["-device", "usb-tablet"]
            arguments += ["-device", "usb-kbd"]
            arguments += ["-nic", "user,model=e1000"]
            arguments += ["-boot", "c"]
            if let biosDirectory = x86BIOSDirectory(videoDevice: manifest.videoDevice) {
                arguments += ["-L", biosDirectory.path]
            }
        } else if isX86VM {
            // The generic x86 guests use the PC device set: SeaBIOS and the
            // VGA ROM from pcbios, an IDE disk, USB input and an e1000 NIC.
            // The video adapter comes from the manifest: "std" uses the
            // bundled vgabios-stdvga.bin, while "virtio" adds virtio-gpu-pci
            // without a VGA option ROM. pcbios ships neither vgabios-virtio.bin
            // nor vgabios-vmware.bin, so -vga virtio and -vga vmware fail.
            if manifest.videoDevice == "virtio" {
                arguments += ["-vga", "none", "-device", "virtio-gpu-pci"]
            } else {
                arguments += ["-vga", "std"]
            }
            arguments += ["-usb"]
            arguments += ["-device", "usb-tablet"]
            arguments += ["-device", "usb-kbd"]
            arguments += ["-nic", "user,model=e1000"]
            arguments += ["-boot", "c"]
            if let biosDirectory = x86BIOSDirectory(videoDevice: manifest.videoDevice) {
                arguments += ["-L", biosDirectory.path]
            }
        } else if instance.brand == .windowsPhone {
            // Legacy ARM32 Windows Phone installs use VGA and USB input, not
            // virtio devices that Windows has no drivers for.
            arguments += ["-device", "VGA"]
            arguments += ["-device", "ich9-usb-ehci1"]
            arguments += ["-device", "usb-kbd"]
            arguments += ["-device", "usb-tablet"]
        } else {
            if !extra.contains("virtio-gpu-pci") && instance.brand != .iphone {
                // Give the guest the phone panel size in its EDID. Without
                // this, virtio-gpu reports 1024x768 and the guest draws a
                // landscape tablet instead of the phone panel.
                let width = max(manifest.displayWidth, 320)
                let height = max(manifest.displayHeight, 480)
                arguments += ["-device", "virtio-gpu-pci,xres=\(width),yres=\(height)"]
            }
            if isOpenHarmony {
                // OpenHarmony's QEMU image expects the PCI input devices from
                // its own boot profile, not the virtio-mmio ones Linux uses.
                arguments += ["-device", "virtio-tablet-pci"]
                arguments += ["-device", "virtio-keyboard-pci"]
            } else {
                if !extra.contains("virtio-tablet") && !usesAndroidVM {
                    arguments += ["-device", "virtio-tablet"]
                }
                if !extra.contains("virtio-keyboard") && !usesAndroidVM {
                    arguments += ["-device", "virtio-keyboard"]
                }
            }
        }

        // Sound card for the WAV output. Only devices that exist in the
        // bundled QEMU core are added: virtio-snd on ARM virt machines and
        // Intel HDA on the x86 PC machines. A guest system without a driver
        // for the card simply stays silent; it is never a boot error.
        // The legacy ARM32 Windows Phone path is skipped: its 32-bit guest
        // has no virtio driver and highmem is off.
        let isLegacyARMWindowsPhone = instance.brand == .windowsPhone && !isWindowsX86
        if audioWav != nil {
            if isWindowsX86 {
                // q35 machine: the ICH9 HDA controller.
                arguments += ["-device", "ich9-intel-hda"]
                arguments += ["-device", "hda-duplex"]
            } else if isX86VM {
                // Generic x86 PC machine (LuneOS, BlackBerry 10, Ubuntu Touch).
                arguments += ["-device", "intel-hda"]
                arguments += ["-device", "hda-duplex"]
            } else if !isLegacyARMWindowsPhone, machine.contains("virt") {
                arguments += ["-device", "virtio-sound-pci"]
            }
        }

        return arguments
    }

    /// Creates a fresh WAV file path for QEMU's sound output and removes
    /// files left by an earlier boot. Returns nil when the folder cannot be
    /// made or the path would confuse QEMU's option parser.
    private func makeAudioWavPath() -> String? {
        let manager = FileManager.default
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ephone-audio", isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
            if let old = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                for file in old where file.lastPathComponent.hasPrefix("audio-") {
                    try? manager.removeItem(at: file)
                }
            }
        } catch {
            return nil
        }
        let path = folder.appendingPathComponent("audio-\(UUID().uuidString).wav").path
        guard !path.contains(",") && !path.contains("\n") else { return nil }
        return path
    }

    /// Creates a UNIX socket path for QEMU's monitor in the temp folder.
    /// sockaddr_un limits a socket path to 104 bytes on iOS, so the name is
    /// short and the path is checked. Old monitor sockets are removed.
    /// Returns nil when the temp path is too long or has a comma.
    private static func makeMonitorPath() -> String? {
        let manager = FileManager.default
        let tmp = NSTemporaryDirectory()
        if let names = try? manager.contentsOfDirectory(atPath: tmp) {
            for name in names where name.hasPrefix("em") && name.hasSuffix(".sock") {
                try? manager.removeItem(atPath: (tmp as NSString).appendingPathComponent(name))
            }
        }
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        let path = (tmp as NSString).appendingPathComponent("em\(suffix).sock")
        guard path.utf8.count <= 100, !path.contains(","), !path.contains("\n") else { return nil }
        return path
    }

    /// Makes a device name safe for QEMU's comma-separated option parser and
    /// for the newline-separated argument list.
    private func sanitizedQEMUName(_ raw: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            if scalar == "," {
                result.append("_")
            } else if scalar.value < 0x20 || scalar.value == 0x7F {
                result.append(" ")
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "ePhone" : String(trimmed.prefix(48))
    }

    /// Folder with the SeaBIOS, std VGA and e1000 option ROMs for the x86 core.
    private func x86BIOSDirectory(videoDevice: String? = nil) -> URL? {
        // A virtio-gpu guest uses no VGA option ROM, so SeaBIOS is enough.
        let needsStdVGA = videoDevice != "virtio"
        var candidates: [URL] = [Bundle.main.bundleURL.appendingPathComponent("pcbios", isDirectory: true)]
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("pcbios", isDirectory: true))
        }
        for directory in candidates {
            let bios = directory.appendingPathComponent("bios-256k.bin")
            let vga = directory.appendingPathComponent("vgabios-stdvga.bin")
            if FileManager.default.fileExists(atPath: bios.path),
               (!needsStdVGA || FileManager.default.fileExists(atPath: vga.path)) {
                return directory
            }
        }
        return nil
    }

    /// Real format of a flash file, read from its first four bytes.
    ///
    /// The ready Android image ships its UEFI variable store as a qcow2 file
    /// with a 64 MiB virtual size. A raw read sees only the 327 KB container,
    /// and QEMU stops with a flash size error before the first instruction.
    private func flashFormat(for url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let header = try? handle.read(upToCount: 4),
              header.count == 4 else {
            return "raw"
        }
        try? handle.close()
        if [UInt8](header) == [0x51, 0x46, 0x49, 0xFB] {
            return "qcow2"
        }
        return "raw"
    }

    /// Removes flags that the builder owns, so the catalogue extras cannot
    /// override the manifest or add a second display.
    private func sanitizedExtraArguments(_ extras: [String]) -> [String] {
        let blockedFlags: Set<String> = [
            "-M", "-machine", "-cpu", "-m", "-smp", "-accel", "-display",
            "-append", "-kernel", "-initrd", "-bios", "-drive", "-serial",
            "-audiodev", "-netdev", "-rtc", "-name", "-device",
            "-L", "-usb", "-nic", "-boot", "-vga"
        ]
        let blockedDevices: Set<String> = ["virtio-gpu-pci", "virtio-tablet", "virtio-keyboard"]

        var result: [String] = []
        var index = 0
        while index < extras.count {
            let token = extras[index]
            if token == "-device", index + 1 < extras.count {
                let value = extras[index + 1]
                let deviceName = value.split(separator: ",").first.map(String.init) ?? value
                if !blockedDevices.contains(deviceName) {
                    result.append(token)
                    result.append(value)
                }
                index += 2
                continue
            }
            if blockedFlags.contains(token) {
                index += (index + 1 < extras.count) ? 2 : 1
                continue
            }
            result.append(token)
            index += 1
        }
        return result
    }

    private func diskFormat(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "qcow2": return "qcow2"
        case "vhd": return "vpc"
        case "vhdx": return "vhdx"
        case "vmdk": return "vmdk"
        default: return "raw"
        }
    }

    // MARK: - Input

    /// Sends a key down or up event. QEMU's input hooks take its big lock, so
    /// the call runs on the serial input queue, never on the main thread.
    func send(button: HardwareButton, isDown: Bool) {
        guard state == .running else { return }
        let code = button.linuxKeyCode
        let down: Int32 = isDown ? 1 : 0
        inputQueue.async {
            ephone_qemu_send_key(code, down)
        }
    }

    /// Sends a full press (down + up) for a button.
    func tap(button: HardwareButton) {
        guard state == .running else { return }
        let code = button.linuxKeyCode
        inputQueue.async {
            ephone_qemu_send_key(code, 1)
            usleep(90_000)
            ephone_qemu_send_key(code, 0)
        }
    }

    /// Sends one contact of a multi-touch gesture.
    func sendTouch(slot: Int, phase: TouchPhase, normalizedPoint: CGPoint) {
        guard state == .running else { return }
        let width = max(1, Int(displaySize.width))
        let height = max(1, Int(displaySize.height))
        let clampedX = min(max(normalizedPoint.x, 0), 1)
        let clampedY = min(max(normalizedPoint.y, 0), 1)
        let x = Int32((clampedX * CGFloat(width)).rounded())
        let y = Int32((clampedY * CGFloat(height)).rounded())
        let down: Int32 = phase == .ended ? 0 : 1
        inputQueue.async {
            ephone_qemu_send_touch(Int32(slot), down, x, y)
        }
    }

    // MARK: - Framebuffer

    /// True when the core has at least one real guest frame to draw.
    func hasGuestFrame() -> Bool {
        ephone_qemu_copy_frame(nil, 0, nil, nil, nil, nil) > 0
    }

    /// Copies the newest guest frame into a fresh buffer. Returns nil when no
    /// guest frame exists yet. Safe against QEMU freeing its surface.
    func copyCurrentFrame() -> (pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int, pixelFormat: Int32)? {
        var width: Int32 = 0
        var height: Int32 = 0
        var bytesPerRow: Int32 = 0
        var pixelFormat: Int32 = 0
        let needed = ephone_qemu_copy_frame(nil, 0, &width, &height, &bytesPerRow, &pixelFormat)
        guard needed > 0, needed <= 64 * 1024 * 1024,
              width > 0, height > 0, width <= 8192, height <= 8192,
              bytesPerRow >= width * 4 else { return nil }
        var pixels = [UInt8](repeating: 0, count: Int(needed))
        let copied = pixels.withUnsafeMutableBufferPointer { buffer in
            ephone_qemu_copy_frame(buffer.baseAddress, Int32(buffer.count),
                                   &width, &height, &bytesPerRow, &pixelFormat)
        }
        guard copied > 0, Int(copied) <= pixels.count,
              width > 0, height > 0, width <= 8192, height <= 8192,
              bytesPerRow >= width * 4 else { return nil }
        let frame = (pixels, Int(width), Int(height), Int(bytesPerRow), pixelFormat)
        if Thread.isMainThread {
            lastGoodFrame = frame
        }
        return frame
    }

    /// Called by the Metal view after a frame is drawn.
    func recordRenderedFrame(displayWidth: Int, displayHeight: Int) {
        let newSize = CGSize(width: displayWidth, height: displayHeight)
        if displaySize != newSize && displayWidth > 0 && displayHeight > 0 {
            displaySize = newSize
            if lastLoggedFrameSize != newSize {
                lastLoggedFrameSize = newSize
                appendLog("Guest display: \(displayWidth)×\(displayHeight)")
            }
        }

        frameCounter += 1
        let now = Date()
        let elapsed = now.timeIntervalSince(statsDate)
        if elapsed >= 1.0 {
            fps = Double(frameCounter) / elapsed
            frameCounter = 0
            statsDate = now
            ramUsageMB = SystemMetrics.residentMemoryMB()
        }
    }

    /// Updates the JIT badge without changing the running machine.
    func refreshJITStatus() {
        ephone_qemu_reset_jit_probe()
        jitStatus = JITDetector.current()
        coreReport = QEMUCoreSupport.report(for: instance.brand, architecture: guestArchitecture)
        appendLog("JIT probe: \(jitStatus.summary)")
    }

    /// Re-reads the core search result after a core is imported or installed.
    func refreshCoreStatus() {
        coreReport = QEMUCoreSupport.report(for: instance.brand, architecture: guestArchitecture)
    }

    // MARK: - Thumbnail

    /// Writes the current guest frame to the phone row thumbnail. Called
    /// before the machine stops, so the Library shows the last real screen.
    /// The frame copy is quick; the PNG encode runs off the main thread.
    func saveThumbnail() {
        let current = copyCurrentFrame() ?? lastGoodFrame
        guard let frame = current,
              FileManager.default.fileExists(atPath: instance.directoryURL.path) else { return }
        let destination = instance.snapshotThumbnailURL
        DispatchQueue.global(qos: .utility).async {
            let wrote = SnapshotThumbnail.write(pixels: frame.pixels,
                                                width: frame.width,
                                                height: frame.height,
                                                bytesPerRow: frame.bytesPerRow,
                                                pixelFormat: frame.pixelFormat,
                                                to: destination)
            guard wrote else { return }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .ePhoneThumbnailUpdated, object: nil)
            }
        }
    }

    // MARK: - Logging

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.logLines.append(line)
            if self.logLines.count > 300 {
                self.logLines.removeFirst(self.logLines.count - 300)
            }
        }
    }

    /// Text used by the boot log sheet.
    var logText: String {
        logLines.joined(separator: "\n")
    }
}

// MARK: - Errors

private enum EngineError: LocalizedError {
    case missingDisk(String)
    case missingFile(String, String)
    case notAFile(String, String)
    case noBootSource
    case plainFilesOnly
    case coreMissing(String)
    case biosMissing
    case startFailed(Int32, String)

    var errorDescription: String? {
        switch self {
        case .missingDisk(let name):
            return "The disk image \(name) is missing. Re-create the ePhone or import a firmware file."
        case .missingFile(let label, let name):
            return "The \(label.lowercased()) \(name) is missing from this phone. Re-create the ePhone to install it again."
        case .notAFile(let label, let name):
            return "The \(label.lowercased()) \(name) is a folder, not a file. QEMU needs a disk image or boot file here."
        case .noBootSource:
            return "This phone has no boot files that QEMU can start. It needs a kernel or UEFI firmware. A raw GSI disk alone cannot boot."
        case .plainFilesOnly:
            return "This phone holds plain files and has no QEMU boot disk, so there is nothing to start. You can open its files in the Files app."
        case .coreMissing(let detail):
            return detail.isEmpty ? "The QEMU core did not load." : detail
        case .biosMissing:
            return "The x86 BIOS files are missing from this app bundle. Reinstall the full IPA with the QEMU cores and the pcbios folder."
        case .startFailed(let code, let detail):
            return "QEMU did not start (code \(code)). \(detail)"
        }
    }
}

extension Notification.Name {
    /// Posted after a phone row thumbnail is rewritten.
    static let ePhoneThumbnailUpdated = Notification.Name("ePhoneThumbnailUpdated")
}

// MARK: - Thumbnail writer

enum SnapshotThumbnail {
    /// Converts one copied BGRA/RGBA guest frame to a PNG thumbnail.
    @discardableResult
    static func write(pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int,
                      pixelFormat: Int32, to url: URL) -> Bool {
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              pixels.count >= bytesPerRow * height else { return false }

        let alphaInfo: CGImageAlphaInfo = pixelFormat == 1 ? .premultipliedLast : .premultipliedFirst
        let byteOrder: CGBitmapInfo = pixelFormat == 1 ? CGBitmapInfo.byteOrder32Big : CGBitmapInfo.byteOrder32Little
        let bitmapInfo = CGBitmapInfo(rawValue: alphaInfo.rawValue).union(byteOrder)

        // The alpha byte of a guest frame can be 0 (XRGB/XBGR surfaces), which
        // would make the PNG fully transparent. Force every pixel opaque.
        var opaque = pixels
        var alphaIndex = 3
        while alphaIndex < opaque.count {
            opaque[alphaIndex] = 255
            alphaIndex += 4
        }

        var image: CGImage?
        opaque.withUnsafeBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: UnsafeMutableRawPointer(mutating: base),
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: bitmapInfo.rawValue) else {
                return
            }
            image = context.makeImage()
        }
        guard let cgImage = image else { return false }
        let uiImage = UIImage(cgImage: cgImage)

        guard let data = uiImage.pngData() else { return false }
        do {
            // Never create the phone folder here: a thumbnail written for a
            // phone that was just deleted must not bring its folder back.
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else {
                return false
            }
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
