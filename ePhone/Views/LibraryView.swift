//
//  LibraryView.swift
//  ePhone
//
//  Native home screen: the phone library in a grouped list with native
//  navigation, status rows and boot controls.
//

import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

struct HomeLibraryView: View {
    @ObservedObject var store: LibraryStore

    @State private var activeSheet: LibrarySheet?
    @State private var bootTarget: VirtualPhoneInstance?
    @State private var activeAlert: LibraryAlert?
    @State private var showImporter = false
    @State private var jitStatus = JITDetector.current()
    @State private var coreInstalled = QEMUCoreSupport.hasAnyCore()
    @State private var coreSetupBrand: PhoneBrand = .android
    @State private var coreSetupArchitecture: PhoneArchitecture = .aarch64

    /// True for the CI screenshots (scripts/capture-app-screenshots.sh).
    /// Rows that only reflect the Simulator (no bundled engine, Mac CPU and
    /// RAM values) are hidden so the pictures show the same screens as on
    /// an iPhone.
    private let isScreenshotRun = ScreenshotMode.isActive
    private let docsURL = URL(string: "https://ephone-ios.github.io/ePhone/")!
    private let discordURL = URL(string: "https://discord.gg/W5KYmvntRf")!

    var body: some View {
        NavigationView {
            List {
                if let activity = store.backupActivity {
                    backupActivitySection(activity)
                }

                if !coreInstalled && !isScreenshotRun {
                    Section {
                        Button(action: {
                            refreshRuntimeState()
                            activeSheet = .core
                        }) {
                            statusRow(icon: "cpu",
                                      tint: .orange,
                                      title: "Emulator core missing",
                                      subtitle: "This app has no engine for this phone.")
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !isScreenshotRun {
                    statusSection
                }

                if let notice = store.autotuneNotice, !isScreenshotRun {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "wand.and.stars")
                                .foregroundColor(.green)
                            Text(notice)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Spacer(minLength: 4)
                            Button(action: { store.dismissAutotuneNotice() }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss")
                        }
                    }
                }

                phonesSection

                backupSection

                Section {
                    Link(destination: docsURL) {
                        Label("Docs and phone notes", systemImage: "book")
                    }
                    Link(destination: discordURL) {
                        Label("Discord: support and updates", systemImage: "bubble.left.and.bubble.right")
                    }
                } footer: {
                    Text("Setup steps, storage needs and notes for every system are in the docs. Get help, report bugs, ask for features and hear about updates first on Discord.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("ePhone")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { activeSheet = .create }) {
                        Label("New ePhone", systemImage: "plus")
                    }
                    .accessibilityLabel("New ePhone")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(action: { showImporter = true }) {
                            Label("Import phone backup…", systemImage: "square.and.arrow.down")
                        }
                        .disabled(store.backupActivity != nil)
                        Button(action: { openSharedFolder() }) {
                            Label("Open Shared folder", systemImage: "folder")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Backup and shared folder")
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            store.reload()
            store.applyRecommendedRAMOnce()
            refreshRuntimeState()
            // The screenshot job can open the brand tiles or one tile's
            // setup screen by itself. The short delay lets the Library
            // appear first so the sheet presents cleanly.
            if isScreenshotRun && (ScreenshotMode.screen == "tiles" || ScreenshotMode.screen == "setup") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .create
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshRuntimeState()
        }
        .sheet(item: $activeSheet, onDismiss: { store.reload(); refreshRuntimeState() }) { sheet in
            switch sheet {
            case .create:
                CreatePhoneSheetView(store: store)
            case .jit:
                JITStatusSheet(status: jitStatus,
                               coreTarget: CoreSetupTarget(brand: coreSetupBrand,
                                                           architecture: coreSetupArchitecture,
                                                           installed: coreInstalled),
                               onChange: { jitStatus = $0 })
            case .core:
                CoreSetupSheet(brand: coreSetupBrand, architecture: coreSetupArchitecture) {
                    refreshRuntimeState()
                }
            case .ram(let instance):
                PhoneResourcesSheet(instance: instance, store: store)
            case .device:
                DeviceOptimizerSheet(store: store)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.zip],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { startImport(url) }
            case .failure(let error):
                let nsError = error as NSError
                if nsError.code != NSUserCancelledError {
                    activeAlert = .message(title: "Could not import the backup",
                                           message: error.localizedDescription)
                }
            }
        }
        .fullScreenCover(item: $bootTarget, onDismiss: { store.reload(); refreshRuntimeState() }) { instance in
            if instance.brand == .iphone {
                IPhoneScreenView(instance: instance)
            } else {
                EmulatorScreenView(instance: instance)
            }
        }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .delete(let instance):
                return Alert(title: Text("Delete \(instance.name)?"),
                             message: Text("This removes the device folder, its disks and snapshots. This cannot be undone."),
                             primaryButton: .destructive(Text("Delete")) {
                                 delete(instance)
                             },
                             secondaryButton: .cancel())
            case .message(let title, let message):
                return Alert(title: Text(title),
                             message: Text(message),
                             dismissButton: .default(Text("OK")))
            }
        }
    }

    private var deviceProfile: DeviceProfile {
        DeviceProfile.current()
    }

    private var statusSection: some View {
        Section {
            Button(action: { activeSheet = .jit }) {
                statusRow(icon: jitStatus.isActive ? "bolt.fill" : "tortoise.fill",
                          tint: jitStatus.isActive ? .green : .orange,
                          title: jitStatus.badgeText,
                          subtitle: jitStatus.subtitleText)
            }
            .buttonStyle(.plain)

            Button(action: { activeSheet = .device }) {
                statusRow(icon: "iphone",
                          tint: BrandTheme.accent(.android),
                          title: deviceProfile.modelName,
                          subtitle: "\(deviceProfile.cpuCores) CPU cores · \(SystemMetrics.memoryText(deviceProfile.deviceMemoryMB)) RAM")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("This iPhone and device check")
        } header: {
            Text("This iPhone")
        }
    }

    private func statusRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.gray.opacity(0.6))
        }
        .contentShape(Rectangle())
    }

    private var phonesSection: some View {
        Section {
            if store.instances.isEmpty {
                emptyState
            } else {
                ForEach(store.instances) { instance in
                    DeviceLibraryRow(instance: instance,
                                     isCloning: store.cloningSourceIDs.contains(instance.id),
                                     onBoot: { bootTarget = instance },
                                     onRAM: { activeSheet = .ram(instance) },
                                     onClone: { clone(instance) },
                                     onExport: { exportBackup(instance) },
                                     onDelete: { requestDelete(instance) })
                }
            }
        } header: {
            HStack {
                Text("Phones")
                Spacer()
                if !store.instances.isEmpty {
                    Text("\(store.instances.count)")
                }
            }
        } footer: {
            if !store.instances.isEmpty {
                Text("Tap Boot to start a phone. Swipe a row or long press it for RAM, clone and delete.")
            }
        }
    }

    // MARK: - Backup and Shared folder

    /// Banner shown at the top of the Library while a phone is exported or a
    /// backup is imported. Cancel stops the work at its next chunk.
    private func backupActivitySection(_ activity: BackupActivity) -> some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                ProgressView(value: min(max(activity.progress, 0), 1))
                    .frame(width: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(activity.detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("Cancel") { store.cancelBackup() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundColor(.orange)
            }
        } header: {
            Text(activity.kind == .export ? "Exporting a backup" : "Importing a backup")
        }
    }

    private var backupSection: some View {
        Section {
            Button(action: { showImporter = true }) {
                Label("Import phone backup…", systemImage: "square.and.arrow.down")
            }
            .disabled(store.backupActivity != nil)
            Button(action: { openSharedFolder() }) {
                Label("Open Shared folder", systemImage: "folder")
            }
        } header: {
            Text("Backup and shared folder")
        } footer: {
            Text("Export backup saves a phone as a zip in the Shared folder. Long press a phone and choose Export backup. Shared shows in the Files app under On My iPhone → ePhone → Shared, so you can copy backups to a computer or another phone. Import phone backup restores a phone from a zip as a new phone, so the original stays.")
        }
    }

    /// Opens the Files app at the Shared folder. When Files cannot be opened
    /// from a link, shows where to find the folder instead.
    private func openSharedFolder() {
        guard AppPaths.ensureSharedFolder() != nil else {
            activeAlert = .message(title: "Shared folder",
                                   message: "The Shared folder could not be created. A file named Shared blocks its place in the ePhone folder.")
            return
        }
        let path = AppPaths.sharedFolder.path
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let url = URL(string: "shareddocuments://" + encoded) else {
            showSharedFolderHelp()
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            if !success {
                DispatchQueue.main.async { showSharedFolderHelp() }
            }
        }
    }

    private func showSharedFolderHelp() {
        activeAlert = .message(title: "Shared folder",
                               message: "Open the Files app, then go to On My iPhone → ePhone → Shared.")
    }

    /// Exports one phone to a zip in the Shared folder.
    private func exportBackup(_ instance: VirtualPhoneInstance) {
        guard store.backupActivity == nil else { return }
        store.exportBackup(instance) { result in
            switch result {
            case .success(let url):
                activeAlert = .message(title: "Backup saved",
                                       message: "\(url.lastPathComponent) is in the Shared folder. Open Shared in the Files app (On My iPhone → ePhone → Shared) to share it or copy it to a computer.")
            case .failure(let error):
                if PhoneBackup.isCancellation(error) { return }
                activeAlert = .message(title: "Could not export \(instance.name)",
                                       message: error.localizedDescription)
            }
        }
    }

    /// Starts an import of a zip the picker returned.
    private func startImport(_ url: URL) {
        guard store.backupActivity == nil else { return }
        store.importBackup(from: url) { result in
            switch result {
            case .success(let instance):
                refreshRuntimeState()
                activeAlert = .message(title: "Imported \(instance.name)",
                                       message: "The phone is in your Library with its own copy of the files. The original phone was not changed.")
            case .failure(let error):
                if PhoneBackup.isCancellation(error) { return }
                activeAlert = .message(title: "Could not import the backup",
                                       message: error.localizedDescription)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.secondary)
            Text("No ePhones yet")
                .font(.headline)
                Text("Create a phone in one tap. Xubit, Linux, Pixel, Galaxy, Redmi, OnePlus, OPPO, Tecno, Infinix, Mate, Palm, Alcatel, BlackBerry, Windows Phone, Amazon and iPhone each install from a preset and boot on their own engine.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button(action: { activeSheet = .create }) {
                Label("Create your first ePhone", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .listRowBackground(Color.clear)
    }

    private func refreshRuntimeState() {
        // Pick up a JIT core copied into the app's folder in Files.
        ephone_qemu_reset_jit_probe()
        jitStatus = JITDetector.current()
        // One helper owns the target and status for the banner and Settings.
        let target = QEMUCoreSupport.setupTarget(for: store.instances)
        coreSetupBrand = target.brand
        coreSetupArchitecture = target.architecture
        // The helper reports an iPhone-only library as ready, because it runs
        // on S5LBox and never needs the QEMU core.
        coreInstalled = target.installed
    }

    private func clone(_ instance: VirtualPhoneInstance) {
        // The store copies the folder on a background queue and adds the
        // clone to `instances` on the main thread when the copy is done. The
        // row disables Clone while its id is in cloningSourceIDs.
        store.clone(instance) { success in
            refreshRuntimeState()
            guard !success else { return }
            let detail = store.lastError ?? "The phone could not be copied."
            // Let the menu or swipe action close before the alert is shown.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                activeAlert = .message(title: "Could not clone \(instance.name)", message: detail)
            }
        }
    }

    /// Opens the delete confirmation after the tapped menu or context menu has
    /// closed. Presenting an alert in the same frame as a menu action can drop
    /// it, which made Delete do nothing.
    private func requestDelete(_ instance: VirtualPhoneInstance) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            activeAlert = .delete(instance)
        }
    }

    private func delete(_ instance: VirtualPhoneInstance) {
        if store.delete(instance) {
            refreshRuntimeState()
            return
        }
        let detail = store.lastError ?? "The device folder could not be removed."
        // The alert binding is cleared while the confirmation alert dismisses,
        // so present the error after that alert has closed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            activeAlert = .message(title: "Could not delete \(instance.name)",
                                   message: "\(detail)\n\nMake sure no phone is running, then try again.")
        }
    }
}

/// One alert presenter for the library. A single `.alert(item:)` serves both
/// the delete confirmation and error messages, so one alert cannot shadow the
/// other (two alert modifiers on the same view caused Delete to do nothing).
enum LibraryAlert: Identifiable {
    case delete(VirtualPhoneInstance)
    case message(title: String, message: String)

    var id: String {
        switch self {
        case .delete(let instance):
            return "delete-\(instance.id.uuidString)"
        case .message(let title, let message):
            return "message-\(title)-\(message)"
        }
    }
}

private enum LibrarySheet: Identifiable {
    case create
    case jit
    case core
    case ram(VirtualPhoneInstance)
    case device

    var id: String {
        switch self {
        case .create: return "create"
        case .jit: return "jit"
        case .core: return "core"
        case .ram(let instance): return "ram-\(instance.id.uuidString)"
        case .device: return "device"
        }
    }
}

// MARK: - Device row

/// One phone in the native library list: a small screen preview, the phone
/// details and a Boot button. RAM, clone and delete live in the swipe actions
/// and the long-press menu.
struct DeviceLibraryRow: View {
    let instance: VirtualPhoneInstance
    /// True while a clone of this phone is being copied.
    var isCloning: Bool = false
    let onBoot: () -> Void
    let onRAM: () -> Void
    let onClone: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            preview

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(instance.name)
                        .font(.headline)
                        .lineLimit(1)
                    if !instance.isProvisioned {
                        Text("Setup")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.orange)
                    }
                }
                Text("\(instance.brand.displayName) · \(instance.presetName)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(instance.resourceSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: onBoot) {
                Label("Boot", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(BrandTheme.accent(instance.brand)))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Boot \(instance.name)")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button(action: { afterMenuDismiss(onBoot) }) {
                Label("Boot", systemImage: "play.fill")
            }
            Button(action: { afterMenuDismiss(onRAM) }) {
                Label("Change RAM", systemImage: "memorychip")
            }
            Button(action: onClone) {
                Label(isCloning ? "Cloning…" : "Clone", systemImage: "plus.square.on.square")
            }
            .disabled(isCloning)
            Button(action: { afterMenuDismiss(onExport) }) {
                Label("Export backup", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
            Button(action: onClone) {
                Label(isCloning ? "Cloning…" : "Clone", systemImage: "plus.square.on.square")
            }
            .disabled(isCloning)
            Button(action: onRAM) {
                Label("RAM", systemImage: "memorychip")
            }
            Button(action: onExport) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .tint(.blue)
        }
        .onAppear { loadThumbnail() }
        .onReceive(NotificationCenter.default.publisher(for: .ePhoneThumbnailUpdated)) { _ in
            loadThumbnail()
        }
    }

    /// Sheets presented in the same frame as a context-menu tap can be
    /// dropped; wait for the menu to close first.
    private func afterMenuDismiss(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: action)
    }

    /// Downsample off the main thread so a full-size snapshot never stalls
    /// scrolling or stays decoded in memory.
    private func loadThumbnail() {
        let url = instance.snapshotThumbnailURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 180,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return
            }
            let thumbnail = UIImage(cgImage: image)
            DispatchQueue.main.async {
                self.thumbnail = thumbnail
            }
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(BrandTheme.wallpaper(instance.brand))
            if let thumbnail = thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: instance.brand.symbolName)
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.9))
            }
        }
        .frame(width: 42, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.15), lineWidth: 0.6)
        )
        .accessibilityHidden(true)
    }
}
