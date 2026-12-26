//
//  SettingsView.swift
//  ePhone
//
//  Native Settings tab: this iPhone's facts, RAM tuning, JIT and signing
//  status, storage and credits. Uses only system SwiftUI components.
//

import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var store: LibraryStore

    @State private var jitStatus = JITDetector.current()
    @State private var profile = DeviceProfile.current()
    @State private var optimizeMessage: String?
    @State private var optimizeFailed = false
    @State private var coreTarget = CoreSetupTarget(brand: .linux, architecture: .aarch64, installed: QEMUCoreSupport.hasAnyCore())
    @State private var storage = StorageSummary()
    @State private var activeSheet: SettingsSheet?
    @AppStorage(AppPreferences.fullScreenEmulationKey) private var fullScreenEmulation = false
    @AppStorage(AppPreferences.soundEnabledKey) private var guestSound = true

    /// True for the CI screenshots. The rows that read this iPhone (or, in
    /// the Simulator, the Mac it runs on) and the code-signing rows are left
    /// out then, so the picture shows the normal Settings sections.
    private let isScreenshotRun = ScreenshotMode.isActive
    private let docsURL = URL(string: "https://ephone-ios.github.io/ePhone/")!
    private let discordURL = URL(string: "https://discord.gg/W5KYmvntRf")!

    var body: some View {
        NavigationView {
            List {
                if !isScreenshotRun {
                    myIPhoneSection
                }
                ramSection
                emulationSection
                if !isScreenshotRun {
                    jitSection
                }
                storageSection
                communitySection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
            .sheet(item: $activeSheet, onDismiss: { refresh() }) { sheet in
                switch sheet {
                case .jit:
                    JITStatusSheet(status: jitStatus, coreTarget: coreTarget, onChange: { _ in refresh() })
                case .core:
                    CoreSetupSheet(brand: coreTarget.brand, architecture: coreTarget.architecture) {
                        refresh()
                    }
                case .phoneChecks:
                    DeviceOptimizerSheet(store: store)
                case .ram(let instance):
                    PhoneResourcesSheet(instance: instance, store: store)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - My iPhone

    private var myIPhoneSection: some View {
        Section {
            InfoRow(title: "Model", value: profile.modelName)
            InfoRow(title: "Chip", value: profile.chipName ?? "Not in ePhone's list")
            InfoRow(title: "iOS", value: profile.systemVersion)
            InfoRow(title: "CPU", value: "\(profile.cpuCores) core\(profile.cpuCores == 1 ? "" : "s")")
            InfoRow(title: "Memory", value: SystemMetrics.memoryText(profile.deviceMemoryMB))
            InfoRow(title: "Free for ePhone",
                    value: profile.availableToAppMB > 0 ? SystemMetrics.memoryText(profile.availableToAppMB) : "Not reported")
            InfoRow(title: "Safe guest memory", value: SystemMetrics.ramText(max(256, GuestResources.headroomAvailableMB())))
        } header: {
            Text("This iPhone")
        } footer: {
            Text("Read from this iPhone when Settings opens. Safe guest memory is the room left for a guest after QEMU and the app.")
        }
    }

    // MARK: - RAM tuning

    private var ramSection: some View {
        Section {
            if store.instances.isEmpty {
                Text("No phones yet. Each new phone starts at the recommended RAM for this iPhone.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(store.instances) { instance in
                    ramRow(instance)
                }
                Button(action: optimiseAll) {
                    Label("Optimise all phones", systemImage: "wand.and.stars")
                }
            }
            if let message = optimizeMessage {
                Label(message, systemImage: optimizeFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundColor(optimizeFailed ? .orange : .green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: { activeSheet = .phoneChecks }) {
                Label("Device check and recommendations", systemImage: "iphone")
            }
        } header: {
            Text("RAM tuning")
        } footer: {
            Text("The recommended RAM comes from this iPhone's memory headroom. Optimise all phones sets every QEMU phone to the value recommended for this iPhone. The fixed-RAM iPhone 3G is skipped.")
        }
    }

    private func ramRow(_ instance: VirtualPhoneInstance) -> some View {
        let manifest = DeviceManifest.load(from: instance.directoryURL)
        let plainFiles = manifest?.guestProfile == "plainfiles"
        let fixedIPhone = instance.brand == .iphone
        let limits = GuestResources.ramLimits(brand: instance.brand,
                                              manifest: manifest,
                                              gsiAttached: GSIImporter.isGSIPhone(instance))
        let recommended = profile.recommendedRAM(for: limits)
        let detail: String
        let color: Color
        if plainFiles {
            detail = "Plain files · no QEMU boot disk"
            color = .secondary
        } else if fixedIPhone {
            detail = "Fixed \(SystemMetrics.ramText(limits.maximumMB)) · S5LBox engine"
            color = .secondary
        } else {
            detail = "Stored \(SystemMetrics.ramText(instance.ramMB)) · Recommended \(SystemMetrics.ramText(recommended))"
            color = instance.ramMB == recommended ? .green : .orange
        }
        return Button(action: {
            guard !plainFiles, !fixedIPhone else { return }
            activeSheet = .ram(instance)
        }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(instance.name)
                        .font(.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(color)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if !plainFiles && !fixedIPhone {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.gray.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(plainFiles || fixedIPhone)
        .accessibilityLabel(plainFiles ? "\(instance.name), plain files, RAM not used" : (fixedIPhone ? "\(instance.name), fixed RAM" : "Change RAM for \(instance.name)"))
    }

    private func optimiseAll() {
        let fresh = DeviceProfile.current()
        profile = fresh
        let summary = store.optimiseRAM(using: fresh)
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
        var text = parts.isEmpty ? "No changes." : parts.joined(separator: ", ") + "."
        if summary.failed > 0, let error = summary.firstError {
            text += " \(error)"
        }
        optimizeFailed = summary.failed > 0
        optimizeMessage = text
    }

    // MARK: - Emulation

    private var emulationSection: some View {
        Section {
            Toggle(isOn: $fullScreenEmulation) {
                Label("Full-screen emulation", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Toggle(isOn: $guestSound) {
                Label("Sound", systemImage: "speaker.wave.2.fill")
            }
        } header: {
            Text("Emulation")
        } footer: {
            Text("Full-screen emulation shows only the phone screen when a phone runs, without the phone frame. A Controls button at the top of the screen brings up the emulator controls. Applies at the next boot.\n\nSound plays audio from QEMU phones on the iPhone speakers when the phone system uses its sound card. Applies at the next boot. The iPhone OS 3.1.3 tile has no sound. The ring/silent switch mutes it.")
        }
    }

    // MARK: - JIT and signing

    private var jitSection: some View {
        Section {
            InfoRow(title: "JIT",
                    value: jitStatus.badgeText,
                    valueColor: jitStatus.isActive ? .green : .orange)
            InfoRow(title: "Debugger", value: jitStatus.isDebugged ? "Attached" : "Not attached")
            InfoRow(title: "JIT core in this build", value: jitStatus.hasJITCore ? "Yes" : "No")
            InfoRow(title: "get-task-allow",
                    value: jitStatus.signing.getTaskAllow.label,
                    valueColor: jitStatus.signing.getTaskAllow == .present ? .green : .orange)
            InfoRow(title: "Provisioning profile", value: jitStatus.signing.profileSummary)
            InfoRow(title: "Emulator core",
                    value: coreTarget.installed ? "Installed" : "Missing",
                    valueColor: coreTarget.installed ? .green : .orange)
            Button(action: { activeSheet = .jit }) {
                Label("JIT and signing details", systemImage: "bolt.horizontal")
            }
            Button(action: { activeSheet = .core }) {
                Label("Core setup", systemImage: "cpu")
            }
        } header: {
            Text("JIT and signing")
        } footer: {
            Text(jitStatus.subtitleText)
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        Section {
            InfoRow(title: "Free space", value: spaceText(storage.freeBytes))
            InfoRow(title: "Total space", value: spaceText(storage.totalBytes))
            InfoRow(title: "ePhone data",
                    value: storage.dataBytes.map { dataText($0) } ?? "Calculating...")
            InfoRow(title: "Phones", value: "\(store.instances.count)")
        } header: {
            Text("Storage")
        } footer: {
            Text("ePhone data is the size of the phone folders in Documents/ePhones.")
        }
    }

    // MARK: - Community

    private var communitySection: some View {
        Section {
            Link(destination: discordURL) {
                Label("Join the Discord server", systemImage: "bubble.left.and.bubble.right")
            }
        } header: {
            Text("Community")
        } footer: {
            Text("Get help, report bugs, ask for new features and hear about updates first on the ePhone Discord server.")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            NavigationLink(destination: CreditsView()) {
                Label("Credits and licenses", systemImage: "doc.text")
            }
            Link(destination: docsURL) {
                Label("Docs and help", systemImage: "book")
            }
            InfoRow(title: "Version", value: versionText)
        } header: {
            Text("About")
        }
    }

    private var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.2.6"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private func refresh() {
        // Pick up a JIT core copied into the app's folder in Files.
        ephone_qemu_reset_jit_probe()
        jitStatus = JITDetector.current()
        profile = DeviceProfile.current()
        coreTarget = QEMUCoreSupport.setupTarget(for: store.instances)
        refreshStorage()
    }

    private func refreshStorage() {
        storage = StorageSummary(freeBytes: AppPaths.freeSpaceBytes(),
                                 totalBytes: AppPaths.totalSpaceBytes(),
                                 dataBytes: nil)
        DispatchQueue.global(qos: .utility).async {
            let used = SettingsView.phoneDataBytes()
            DispatchQueue.main.async {
                storage.dataBytes = used
            }
        }
    }

    /// Allocated size of the phone folders, counted file by file.
    private static func phoneDataBytes() -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: AppPaths.ephonesRoot,
                                                              includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = values.fileAllocatedSize ?? values.fileSize ?? 0
            let (sum, overflow) = total.addingReportingOverflow(Int64(size))
            total = overflow ? Int64.max : sum
        }
        return total
    }

    private func spaceText(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "Not reported" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func dataText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Shared row

private struct InfoRow: View {
    let title: String
    let value: String
    var valueColor: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .foregroundColor(.primary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundColor(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .font(.body)
    }
}

private struct StorageSummary {
    var freeBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var dataBytes: Int64?
}

private enum SettingsSheet: Identifiable {
    case jit
    case core
    case phoneChecks
    case ram(VirtualPhoneInstance)

    var id: String {
        switch self {
        case .jit: return "jit"
        case .core: return "core"
        case .phoneChecks: return "phoneChecks"
        case .ram(let instance): return "ram-\(instance.id.uuidString)"
        }
    }
}

// MARK: - Credits

struct CreditsView: View {
    private let creditsURL = URL(string: "https://ephone-ios.github.io/ePhone/credits/")!

    var body: some View {
        List {
            Section {
                Text("ePhone is a native SwiftUI app that runs phone systems with QEMU and the S5LBox S5L8900 engine for classic iPhone.")
                    .font(.subheadline)
            } header: {
                Text("ePhone")
            }

            Section {
                creditRow("QEMU", "Virtual CPU, memory, devices and disk emulation inside the engines. GPL-2.0-or-later.")
                creditRow("UTM", "The QEMU 10.0.12 source and the shared-library build patch. GPL-2.0-or-later.")
                creditRow("Husk", "The iOS cross-compile recipe for QEMU and its dependencies.")
                creditRow("ePhone adapter", "Entry point, framebuffer, touch, keys, quit and the JIT hooks. GPL-2.0-or-later.")
                creditRow("S5LBox engine", "S5L8900 emulator core, ARMv6 CPU, iPhone OS 3 boot path and writable disk builder for the iPhone tile. MIT, by j0shua-SYSON.")
                creditRow("ePhone ARMv6 engine", "Original CPU, devices, test ROM and tests in Engine/.")
            } header: {
                Text("Emulator engines")
            }

            Section {
                creditRow("EDK2 / AAVMF", "The ARM64 UEFI firmware in the app. BSD-2-Clause-Patent.")
                creditRow("SeaBIOS and QEMU option ROMs", "The x86 BIOS, VGA and network ROMs in pcbios/.")
                creditRow("SWCompression 4.8.6 and BitByteData 2.0.4", "ZIP and XZ extraction and bit-level reads. MIT, by Timofey Solomko.")
                creditRow("StikDebug", "Optional helper that grants JIT memory on supported iOS versions.")
                creditRow("Xubit / QuantumOS", "The project's own free phone system, GPL-3.0-or-later. It uses Debian's ARM64 kernel and BusyBox (GPL-2.0).")
            } header: {
                Text("Firmware and tools")
            }

            Section {
                Text("Phone images are not bundled. Each preset downloads its image from the source named on the images page, and the owner's terms apply. ePhone is not affiliated with Apple or with the phone brands in the catalogue. iPhone, iPad, iOS and App Store are trademarks of Apple Inc.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Link(destination: creditsURL) {
                    Label("Full credits and licenses", systemImage: "safari")
                }
            } header: {
                Text("Images and trademarks")
            } footer: {
                Text("QEMU and the ePhone adapter are GPL-2.0-or-later. Keep the licence and source notices if you share the IPA.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Credits")
    }

    private func creditRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.body)
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}
