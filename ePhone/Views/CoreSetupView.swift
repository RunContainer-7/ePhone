//
//  CoreSetupView.swift
//  ePhone
//
//  Shows whether this build has a usable QEMU engine, where the app looks for
//  one, and lets the user import and test a core file.
//

import SwiftUI
import UIKit

struct CoreSetupSheet: View {
    private enum Sheet: String, Identifiable {
        case picker
        case jit

        var id: String { rawValue }
    }

    let brand: PhoneBrand
    let architecture: PhoneArchitecture
    var onCoreLoaded: (() -> Void)?

    @Environment(\.presentationMode) private var presentationMode
    @State private var report: QEMUCoreReport
    @State private var activeSheet: Sheet?
    @State private var showPaths = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var isTesting = false

    init(brand: PhoneBrand, architecture: PhoneArchitecture? = nil, onCoreLoaded: (() -> Void)? = nil) {
        self.brand = brand
        let resolved = architecture ?? brand.architecture
        self.architecture = resolved
        self.onCoreLoaded = onCoreLoaded
        _report = State(initialValue: QEMUCoreSupport.report(for: brand, architecture: resolved))
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(hex: "07090C").ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if let message = message {
                            messageBanner(message)
                        }
                        explanation
                        if brand.hasShippedCore {
                            expectedFiles
                            actions
                        }
                        searchPaths
                        notes
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Emulator Core")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                        .disabled(isTesting)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isTesting)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .picker:
                DocumentPicker(onPick: { url in
                    activeSheet = nil
                    importCore(url)
                }, onCancel: {
                    activeSheet = nil
                })
            case .jit:
                JITStatusSheet(status: JITDetector.current())
            }
        }
        .onAppear { refresh() }
    }

    // MARK: - Header

    private var header: some View {
        let coreReady = report.isAvailable || report.isFileFound
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((coreReady ? Color.green : Color.orange).opacity(0.16))
                    .frame(width: 52, height: 52)
                Image(systemName: coreReady ? "checkmark.seal.fill" : "cpu")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(coreReady ? .green : .orange)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(report.statusTitle)
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                Text(report.isFileFound
                     ? (report.foundFileName ?? "Core file found")
                     : (!brand.hasShippedCore
                        ? "No \(architecture.displayName) core in this build"
                        : (report.bridgeReportsCore
                           ? "A core for another mode is loaded"
                           : "This IPA has no QEMU engine")))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(coreReady ? .green.opacity(0.85) : .orange.opacity(0.9))
                    .lineLimit(2)
            }
        }
    }

    private func messageBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(messageIsError ? .orange : .green)
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill((messageIsError ? Color.orange : Color.green).opacity(0.10)))
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CORE STATUS")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.35))
            Text(coreExplanation)
                .font(.system(size: 12, weight: .regular, design: .rounded))
                .foregroundColor(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
            Text(coreExplanationDetail)
                .font(.system(size: 11, weight: .regular, design: .rounded))
                .foregroundColor(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var coreExplanation: String {
        if !brand.hasShippedCore {
            return "This build does not include a QEMU core for \(brand.displayName). The bundle ships the ARM64 and x86_64 QEMU cores; the iPhone uses S5LBox."
        }
        if report.isAvailable {
            return "The QEMU core is loaded. Boot can start this phone."
        }
        if report.bridgeReportsCore {
            return "A QEMU core is loaded for another brand or JIT mode. The next Boot loads the right core."
        }
        if report.foundInBundle {
            return "The QEMU core is in this app bundle. Boot loads it automatically; the test below is only a check."
        }
        if report.isFileFound {
            return "A QEMU core file is on this device. Boot loads it automatically."
        }
        return "This app bundle has no QEMU core. Boot stops until a compatible core is added."
    }

    private var coreExplanationDetail: String {
        if !brand.hasShippedCore {
            return brand.coreUnavailableReason ?? "The bundle ships the ARM64 core (Android, Linux ARM64, Huawei, Xubit, GSI and ARM guests) and the x86_64 core (Linux x86 preset, Palm, BlackBerry and Windows Phone). The iPhone uses S5LBox."
        }
        if report.isAvailable {
            return "The core is signed and loaded. Close this screen and tap Boot."
        }
        if report.bridgeReportsCore {
            return "The loaded core does not match this phone. Stop any running phone; the next Boot loads the right core."
        }
        if report.foundInBundle {
            return "Keep the Frameworks folder when you re-sign the IPA, so the signing tool signs the core too."
        }
        return "iOS does not let an app download new executable code and load it. A normal install needs the core inside the signed app. The import below only works on a device that allows unsigned code, for example TrollStore."
    }

    private var expectedFiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FILES ePhone LOOKS FOR")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.35))
            ForEach(Array(report.expectedFileNames.indices), id: \.self) { index in
                expectedFileRow(name: report.expectedFileNames[index], index: index)
            }
            Text("The \(brand.displayName) build uses \(report.binaryName). JIT is \(report.jitEnabled ? "ON" : "OFF") right now. When JIT is ON, ePhone tries the JIT core first (reusing this session's JIT memory after StikDebug grants it) and falls back to the interpreter core if no JIT memory is available. When JIT is OFF, it uses the interpreter core.")
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func expectedFileRow(name: String, index: Int) -> some View {
        HStack(spacing: 7) {
            Text(name)
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text(index == 0 ? report.jitLabel : "fallback")
                .font(.system(size: 7, weight: .heavy, design: .rounded))
                .foregroundColor(.orange.opacity(0.9))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.orange.opacity(0.12)))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(0.04)))
    }

    private var actions: some View {
        VStack(spacing: 9) {
            Button(action: testCore) {
                Label(isTesting ? "Testing the core..." : "Test the core", systemImage: "bolt.horizontal.circle")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.black.opacity(isTesting ? 0.6 : 1))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.orange.opacity(isTesting ? 0.5 : 0.9)))
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isTesting)

            Button(action: { activeSheet = .picker }) {
                Label("Add a core file (TrollStore only)", systemImage: "square.and.arrow.down")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isTesting)

            HStack(spacing: 9) {
                Button(action: { refresh(); message = nil }) {
                    Label("Check again", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(PlainButtonStyle())

                Button(action: { activeSheet = .jit }) {
                    Label("JIT & signing", systemImage: "bolt.fill")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    private var searchPaths: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) { showPaths.toggle() }
            }) {
                HStack(spacing: 5) {
                    Text("FOLDERS ePhone SEARCHES")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.4)
                        .foregroundColor(.white.opacity(0.35))
                    Image(systemName: showPaths ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.white.opacity(0.3))
                }
            }
            .buttonStyle(PlainButtonStyle())

            if showPaths {
                ForEach(report.searchDirectories, id: \.absoluteString) { directory in
                    Text(shortPath(directory.path))
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("NOTES")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.35))
            note("The core must be built for arm64 iOS, export qemu_main (or ephone_qemu_main) and ephone_qemu_copy_frame, and be signed with the same certificate as ePhone. A core without the frame copy hook is unloaded.")
            note("A stock qemu-ios build uses a different loader interface and library name. It will not load unless it is built with these hooks.")
            note("A core is only the CPU emulator. A bootable firmware image is still required. The iPhone tile does not use QEMU: it runs the bundled S5LBox S5L8900 engine.")
            note("JIT ON means a JIT core is in this app and either a debugger is attached, or this session already holds a prepared JIT region. ePhone then loads the JIT core. With Xcode or another debugger on a device without TXM, the core makes its own executable mapping. On TXM, it asks StikDebug for executable memory through the universal.js script on the first JIT boot and reuses that region afterwards. If both routes fail, ePhone loads the interpreter core instead. JIT OFF uses the interpreter core.")
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle()
                .fill(Color.white.opacity(0.25))
                .frame(width: 3, height: 3)
                .padding(.top, 5)
            Text(text)
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundColor(.white.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private func refresh() {
        report = QEMUCoreSupport.report(for: brand, architecture: architecture)
    }

    private func importCore(_ url: URL) {
        do {
            let destination = try QEMUCoreSupport.importCore(from: url, for: brand, architecture: architecture)
            let refreshed = QEMUCoreSupport.report(for: brand, architecture: architecture)
            report = refreshed
            if refreshed.isFileFound {
                message = "Added \(destination.lastPathComponent) to ePhone/cores. Boot loads it."
                messageIsError = false
                onCoreLoaded?()
            } else {
                message = "Added \(destination.lastPathComponent), but ePhone cannot use it right now. Expected \(refreshed.expectedFileName) or \(refreshed.fallbackFileName)."
                messageIsError = true
            }
        } catch {
            message = error.localizedDescription
            messageIsError = true
        }
    }

    private func testCore() {
        guard !isTesting else { return }
        isTesting = true
        message = "Testing the core..."
        messageIsError = false
        // Loading a JIT core waits for StikDebug to prepare its 128 MiB region.
        // Keep that off the main thread so the sheet stays responsive.
        let brand = self.brand
        let architecture = self.architecture
        DispatchQueue.global(qos: .userInitiated).async {
            let result = QEMUCoreSupport.loadCore(for: brand, architecture: architecture)
            DispatchQueue.main.async {
                isTesting = false
                message = result.message
                messageIsError = !result.success
                refresh()
                if result.success {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        onCoreLoaded?()
                    }
                }
            }
        }
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
