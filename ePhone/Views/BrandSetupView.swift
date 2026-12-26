//
//  BrandSetupView.swift
//  ePhone
//
//  Full-screen setup screen for every non-iPhone tile. It uses the same
//  structure as the iPhone 3G setup screen: model facts, device name, Guest
//  RAM, firmware actions and live setup progress. Setup adds the phone to the
//  Library.
//

import SwiftUI
import UIKit

struct BrandSetupView: View {
    @ObservedObject var store: LibraryStore
    let brand: PhoneBrand
    var onDone: (() -> Void)? = nil
    @Environment(\.presentationMode) private var presentationMode
    @StateObject private var provisioner = OneClickProvisioner()

    @State private var name = ""
    @State private var ramMB = 1024
    @State private var limits = GuestRAMLimits(minimumMB: 512, maximumMB: 512, preferredMB: 512)
    @State private var didPrepare = false
    @State private var activeSheet: BrandSetupSheet?
    @State private var savedInstanceID: UUID?
    @State private var coreInstalled = true
    @State private var isLinuxImport = false
    @State private var saveError: String?
    @State private var freeBytes: Int64 = 0

    private let accent = Color.blue

    init(store: LibraryStore, brand: PhoneBrand, onDone: (() -> Void)? = nil) {
        _store = ObservedObject(wrappedValue: store)
        self.brand = brand
        self.onDone = onDone
        // Start the RAM slider at the right range and value, so the first
        // frame never shows a placeholder range.
        let initialPreset = FirmwareCatalog.defaultItem(for: brand) ?? FirmwareCatalog.quantumOS
        let initialLimits = GuestResources.ramLimits(brand: brand, presetID: initialPreset.id)
        _limits = State(initialValue: initialLimits)
        _ramMB = State(initialValue: DeviceProfile.current().recommendedRAM(for: initialLimits))
    }

    /// Every brand has one catalogue preset, so the tile always has a setup
    /// entry. The iPhone tile uses IPhoneSetupView and never reaches this view.
    private var preset: FirmwareCatalogItem {
        FirmwareCatalog.defaultItem(for: brand) ?? FirmwareCatalog.quantumOS
    }

    /// Architecture the setup needs: the x86 core for the x86 presets, the
    /// brand default (ARM64) for every other preset.
    private var presetArchitecture: PhoneArchitecture {
        preset.guestArchitecture ?? brand.architecture
    }

    /// True when the Linux tile runs a local file instead of the Ubuntu Touch
    /// preset. That disk boots through the AArch64 UEFI firmware, so it uses
    /// the ARM64 core and its own RAM limits.
    private var isImportedLinux: Bool {
        brand == .linux && isLinuxImport
    }

    private var setupArchitecture: PhoneArchitecture {
        isImportedLinux ? .aarch64 : presetArchitecture
    }

    /// Presets that run on the x86 core: Ubuntu Touch, LuneOS and the
    /// BlackBerry 10 simulator.
    private var isX86VM: Bool {
        preset.id == FirmwareCatalog.ubuntuTouchID ||
        preset.id == FirmwareCatalog.palmLuneOSID ||
        preset.id == FirmwareCatalog.blackberry10ID
    }

    // MARK: - Body

    var body: some View {
        NavigationView {
            List {
                Section {
                    if isImportedLinux {
                        setupRow("Model", "Linux")
                        setupRow("System", "Imported Linux disk · ARM64 UEFI")
                        setupRow("Engine", "QEMU · ARM64")
                        setupRow("Firmware", "Your imported file")
                        setupRow("Storage", "8 GB data disk")
                    } else {
                        setupRow("Model", modelText)
                        setupRow("System", preset.version)
                        setupRow("Engine", "QEMU · \(presetArchitecture.displayName)")
                        setupRow("Firmware", "About \(preset.sizeText) from \(sourceText)")
                        setupRow("Storage", "About \(preset.setupFreeSpaceGB) GB free at setup")
                        fitRow
                    }
                } header: {
                    Text(isImportedLinux ? "Linux" : modelText)
                } footer: {
                    Text(isImportedLinux
                         ? "The imported Linux disk is set up with the AArch64 UEFI firmware that ships in ePhone. The file stays on this iPhone."
                         : preset.resolvedAvailabilityNote)
                }

                Section("Name") {
                    TextField("\(brand.displayName) 1", text: $name)
                        .disabled(provisioner.isBusy)
                }

                Section {
                    ramRow
                    resourceFacts
                } header: {
                    Text("Resources")
                } footer: {
                    Text(resourcesFooter)
                }

                if !coreInstalled && !ScreenshotMode.isActive {
                    coreSection
                }

                Section {
                    Button(action: { startCreation(localFile: nil) }) {
                        Label("Download \(systemTitle)", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(provisioner.isBusy || provisioner.phase == .completed)

                    Button(action: { activeSheet = .picker }) {
                        Label("Import a file…", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(provisioner.isBusy || provisioner.phase == .completed)
                } header: {
                    Text("Firmware")
                } footer: {
                    Text("Your phone stays in the Library after setup. Keep ePhone open while the files are downloaded and unpacked.")
                }

                if provisioner.isBusy {
                    progressSection
                }

                if let error = provisioner.errorMessage ?? saveError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } header: {
                        Text("Setup stopped")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(brand.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(provisioner.isBusy ? "Stop" : "Cancel") {
                        if provisioner.isBusy {
                            provisioner.cancel()
                        }
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
        .onAppear(perform: prepareInitialState)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            freeBytes = AppPaths.freeSpaceBytes()
        }
        .onChange(of: provisioner.phase) { phase in
            guard phase == .completed, let instance = provisioner.createdInstance else { return }
            guard savedInstanceID != instance.id else { return }
            savedInstanceID = instance.id
            guard store.markProvisioned(instance) else {
                // The phone files are on disk but instance.json could not be
                // written. Stay on the screen and show why.
                saveError = store.lastError ?? "The phone could not be saved. Free some space and try again."
                return
            }
            saveError = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let onDone = onDone {
                    onDone()
                } else {
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .picker:
                DocumentPicker(onPick: { url in
                    activeSheet = nil
                    startCreation(localFile: url)
                }, onCancel: {
                    activeSheet = nil
                })
            case .core:
                CoreSetupSheet(brand: brand, architecture: setupArchitecture) {
                    coreInstalled = QEMUCoreSupport.report(for: brand, architecture: setupArchitecture).isFileFound
                }
            }
        }
        .onDisappear {
            if provisioner.isBusy {
                provisioner.cancel()
            }
        }
    }

    // MARK: - Info text

    private var titleParts: [String] {
        preset.title.components(separatedBy: " / ").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Model name from the preset title, e.g. "Galaxy" or "Alcatel One Touch
    /// Fire". A title without " / " drops its trailing bracket note.
    private var modelText: String {
        if titleParts.count > 1 { return titleParts[0] }
        let title = preset.title
        if let paren = title.firstIndex(of: "(") {
            let base = String(title[..<paren]).trimmingCharacters(in: .whitespaces)
            if !base.isEmpty { return base }
        }
        return title
    }

    /// Short system name for the download button, e.g. "One UI 8" or
    /// "QuantumOS 1.0".
    private var systemTitle: String {
        if let guest = preset.guestSystem, !guest.isEmpty { return guest }
        if titleParts.count > 1 {
            let raw = titleParts[1]
            if let paren = raw.firstIndex(of: "(") {
                let base = String(raw[..<paren]).trimmingCharacters(in: .whitespaces)
                if !base.isEmpty { return base }
            }
            return raw
        }
        return brand.platformLine
    }

    private var sourceText: String {
        if preset.availability == .freeHosted { return "ePhone's release page" }
        let link = preset.downloadURL.lowercased()
        if link.contains("archive.org") { return "Internet Archive" }
        if link.contains("sourceforge.net") { return "SourceForge" }
        if link.contains("amazonaws.com") { return "Amazon's update server" }
        if link.contains("github.com") { return "GitHub" }
        return "the download page"
    }

    // MARK: - Resources

    private var maxGuestRAMMB: Int {
        max(256, GuestResources.headroomAvailableMB())
    }

    private var recommendedRAM: Int {
        DeviceProfile.current().recommendedRAM(for: limits)
    }

    private var ramRange: ClosedRange<Double> {
        let low = Double(min(limits.minimumMB, limits.maximumMB))
        let high = Double(max(limits.minimumMB, limits.maximumMB))
        return low...high
    }

    private var ramRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Guest RAM")
                    .foregroundColor(.primary)
                Spacer(minLength: 8)
                Text(SystemMetrics.ramText(ramMB))
                    .foregroundColor(.secondary)
            }
            .font(.subheadline)
            if ramRange.upperBound > ramRange.lowerBound {
                Slider(value: Binding<Double>(get: { Double(ramMB) },
                                              set: { ramMB = Int($0) }),
                       in: ramRange,
                       step: 256)
                    .tint(accent)
                    .disabled(provisioner.isBusy || provisioner.phase == .completed)
            } else {
                Text("Fixed at \(SystemMetrics.ramText(ramMB)) while the memory iOS gives ePhone stays at this level.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var resourceFacts: some View {
        if isImportedLinux {
            setupRow("CPU", "\(min(2, GuestResources.hostCPUCores)) cores")
            setupRow("Disk", "Your imported disk")
            setupRow("Display", "Set by the guest")
        } else if preset.id == FirmwareCatalog.quantumOS.id {
            setupRow("CPU", "2 cores")
            setupRow("Root disk", "512 MB (fixed)")
            setupRow("Display", "480 × 1040")
        } else if preset.id == FirmwareCatalog.openHarmonyID {
            setupRow("CPU", "\(min(4, GuestResources.hostCPUCores)) cores")
            setupRow("Disks", "6 fixed raw images")
        } else if preset.id == FirmwareCatalog.windowsPhoneX86ID {
            setupRow("CPU", "2 cores (software emulation)")
            setupRow("Disk", "Fixed VHD from the image")
            setupRow("Display", "Set by the guest")
        } else if preset.basePresetID != nil {
            setupRow("CPU", "\(min(GuestResources.gsiCPUCount, GuestResources.hostCPUCores)) cores")
            setupRow("Disks", "LineageOS base + \(preset.guestSystem ?? "GSI") (vdc)")
        } else if preset.id == FirmwareCatalog.alcatelFirefoxOSID || preset.id == FirmwareCatalog.amazonFireOSID {
            let arm = preset.id == FirmwareCatalog.amazonFireOSID ? "ARM64" : "ARM32"
            setupRow("CPU", "\(min(2, GuestResources.hostCPUCores)) cores · \(arm) kernel")
            setupRow("Disks", "system.img + userdata.qcow2")
            setupRow("Display", "Set by the guest")
        } else if isX86VM {
            setupRow("CPU", "2 cores (software emulation)")
            if preset.id == FirmwareCatalog.ubuntuTouchID {
                setupRow("Disk", "Ubuntu Touch x86-64 image")
            } else if preset.id == FirmwareCatalog.palmLuneOSID {
                setupRow("Disk", "LuneOS x86-64 VMware disk")
            } else {
                setupRow("Disk", "BlackBerry 10 simulator disk (grows to 8 GB)")
            }
            setupRow("Display", "Set by the guest")
        } else {
            setupRow("CPU", "\(min(2, GuestResources.hostCPUCores)) cores")
            setupRow("Disks", "Included in the image")
            setupRow("Display", "Set by the guest")
        }
    }

    private var resourceNote: String {
        if isImportedLinux {
            return "This imported Linux disk boots through the AArch64 UEFI firmware that ships in ePhone, so it uses the ARM64 core. The first boot can take several minutes; StikDebug JIT speeds it up."
        }
        if preset.id == FirmwareCatalog.alcatelFirefoxOSID {
            return "The kernel and ramdisk come from boot.img, the 188 MB system.img is the main disk and userdata.qcow2 holds app data. The Guest RAM slider covers 512 MB to 4 GB, limited to the memory headroom iOS gives ePhone. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        if preset.id == FirmwareCatalog.amazonFireOSID {
            return "Setup unpacks the update, takes the kernel and ramdisk from boot.img and rebuilds system.img from the transfer list and the Brotli system data. userdata.qcow2 holds app data. The Guest RAM slider covers 512 MB to 4 GB, limited to the memory headroom iOS gives ePhone. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        if preset.id == FirmwareCatalog.quantumOS.id {
            return "The image carries its own 512 MB disk and uses 2 cores. RAM can be set from 512 MB to 2 GB, limited to the memory headroom iOS gives ePhone. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        if preset.id == FirmwareCatalog.openHarmonyID {
            return "The package fixes the six disks and uses up to 4 cores. RAM can be set from 1 to 4 GB, never more than the memory headroom iOS reports for ePhone. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        if preset.id == FirmwareCatalog.windowsPhoneX86ID {
            return "The ZIP is about 2.2 GB and unpacks to a 2.9 GB dynamic VHD that can grow to 10 GB as Windows writes. Keep free space for it. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        if preset.basePresetID != nil {
            return "After setup, open the phone and, in the LineageOS boot menu, set SELinux to Permissive and choose Boot GSI from /dev/block/vdc. The RAM slider starts at the value recommended for this iPhone and can be lowered. A GSI uses up to 8 cores, never more than this iPhone has."
        }
        if isX86VM {
            return "This preset runs on the x86 core with the PC machine, SeaBIOS, an IDE disk, USB input and an e1000 network card. The first boot takes extra time under the interpreter; StikDebug JIT speeds it up."
        }
        return "The image carries its own disks, so setup does not resize them. The Guest RAM slider still applies, capped by the iPhone headroom."
    }

    private var resourcesFooter: String {
        let headroom = "Recommended for this iPhone: \(SystemMetrics.ramText(recommendedRAM)). Guest RAM is limited to the memory headroom iOS gives ePhone (up to \(SystemMetrics.ramText(maxGuestRAMMB)) now). A bigger guest can make iOS stop the app when a phone boots."
        return "\(headroom)\n\n\(resourceNote)"
    }

    // MARK: - Sections

    private var coreSection: some View {
        Section {
            Button(action: { activeSheet = .core }) {
                Label("Fix emulator core", systemImage: "exclamationmark.triangle.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .tint(.orange)
            .disabled(provisioner.isBusy)
        } header: {
            Text("Emulator core")
        } footer: {
            Text("The emulator core is not ready. Setup still works, and Boot stops until the core is ready.")
        }
    }

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: provisioner.progress)
                    .tint(accent)
                HStack {
                    Text(provisioner.statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text("\(Int((provisioner.progress * 100).rounded()))%")
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                if !provisioner.detailText.isEmpty {
                    Text(provisioner.detailText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !provisioner.speedText.isEmpty {
                    Label(provisioner.speedText, systemImage: "speedometer")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Button(role: .destructive) {
                    provisioner.cancel()
                } label: {
                    Label("Cancel setup", systemImage: "xmark.circle")
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text(provisioner.phase.title)
        } footer: {
            Text("Keep ePhone open while the files are downloaded and unpacked.")
        }
    }

    private func setupRow(_ title: String, _ value: String, valueColor: Color = .secondary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .foregroundColor(.primary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundColor(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private var fitRow: some View {
        // The fit is for the one-tap download. It hides while setup runs so
        // the row never shows the free space from before the download.
        if !provisioner.isBusy, provisioner.phase != .completed {
            let fit = InstallFit.check(brand: brand, freeBytes: freeBytes)
            if let text = fit.text {
                setupRow("Download fit", text, valueColor: fitColor(fit))
            }
        }
    }

    private func fitColor(_ fit: InstallFit) -> Color {
        switch fit {
        case .short: return .orange
        case .fits: return .green
        case .unknown: return .secondary
        }
    }

    // MARK: - Actions

    private func prepareInitialState() {
        guard !didPrepare else { return }
        didPrepare = true
        name = store.uniqueName(for: "\(brand.displayName) 1")
        limits = GuestResources.ramLimits(brand: brand, presetID: preset.id)
        ramMB = DeviceProfile.current().recommendedRAM(for: limits)
        coreInstalled = QEMUCoreSupport.report(for: brand, architecture: setupArchitecture).isFileFound
        freeBytes = AppPaths.freeSpaceBytes()
    }

    private func startCreation(localFile: URL?) {
        guard !provisioner.isBusy, provisioner.phase != .completed else { return }
        // A local file on the Linux tile is an imported Linux disk: it uses
        // the ARM64 core, ARM64 UEFI and the Linux RAM limits. A catalogue
        // download keeps the preset's x86 limits.
        let importedLinux = brand == .linux && localFile != nil
        isLinuxImport = importedLinux
        saveError = nil
        let effectiveLimits = importedLinux
            ? GuestResources.ramLimits(brand: .linux, presetID: nil)
            : GuestResources.ramLimits(brand: brand, presetID: preset.id)
        limits = effectiveLimits
        var effectiveRAM = ramMB
        if importedLinux || effectiveRAM < effectiveLimits.minimumMB || effectiveRAM > effectiveLimits.maximumMB {
            effectiveRAM = DeviceProfile.current().recommendedRAM(for: effectiveLimits)
            ramMB = effectiveRAM
        }
        let architecture: PhoneArchitecture = importedLinux ? .aarch64 : presetArchitecture
        coreInstalled = QEMUCoreSupport.report(for: brand, architecture: architecture).isFileFound
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = store.uniqueName(for: trimmed.isEmpty ? "\(brand.displayName) 1" : trimmed)
        let storageGB = brand.defaultStorageGB
        if let localFile = localFile {
            provisioner.importLocalFile(localFile,
                                        name: finalName,
                                        brand: brand,
                                        preset: preset,
                                        ramMB: effectiveRAM,
                                        storageGB: storageGB)
        } else {
            provisioner.createPhone(name: finalName,
                                    brand: brand,
                                    preset: preset,
                                    ramMB: effectiveRAM,
                                    storageGB: storageGB,
                                    overrideURL: nil)
        }
    }
}

private enum BrandSetupSheet: String, Identifiable {
    case picker
    case core

    var id: String { rawValue }
}
