//
//  IPhoneViews.swift
//  ePhone
//
//  Setup screen for the iPhone 3G tile (iPhone OS 3.1.3) and the emulator
//  screen that shows the S5LBox S5L8900 machine.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Setup screen

/// Presented full screen from the New ePhone chooser when the iPhone tile is tapped.
/// Downloads Apple's iPhone 3G firmware (or imports a user's IPSW), prepares
/// the phone and adds it to the library.
struct IPhoneSetupView: View {
    @ObservedObject var store: LibraryStore
    var onDone: (() -> Void)? = nil
    @Environment(\.presentationMode) private var presentationMode
    @StateObject private var installer = IPhoneInstaller()

    @State private var name = ""
    @State private var didPrepare = false
    @State private var showPicker = false
    @State private var savedInstanceID: UUID?
    @State private var saveError: String?
    @State private var freeBytes: Int64 = 0

    var body: some View {
        NavigationView {
            List {
                Section {
                    setupRow("Model", "iPhone 3G")
                    setupRow("System", "iPhone OS 3.1.3 (7E18)")
                    setupRow("Engine", "S5LBox S5L8900")
                    setupRow("Guest RAM", "128 MB (fixed)")
                    setupRow("CPU", "1 core")
                    setupRow("Firmware", "About 239 MB from Apple")
                    setupRow("Storage", "About 900 MB after setup")
                    if !installer.isBusy, installer.phase != .finished {
                        let fit = InstallFit.check(brand: .iphone, freeBytes: freeBytes)
                        if let text = fit.text {
                            setupRow("This iPhone", text, valueColor: fitColor(fit))
                        }
                    }
                } header: {
                    Text("iPhone 3G")
                } footer: {
                    Text("Apple firmware is not included. ePhone downloads the iPhone 3G firmware directly from Apple, or you can import an iPhone 3G 3.1.3 IPSW you already have. Setup needs about 1.5 GB free while it works.")
                }

                Section("Name") {
                    TextField("iPhone 3G 1", text: $name)
                        .disabled(installer.isBusy)
                }

                Section {
                    Button(action: { startInstall() }) {
                        Label("Download iPhone OS 3.1.3", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(installer.isBusy || installer.phase == .finished)

                    Button(action: { showPicker = true }) {
                        Label("Import IPSW…", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(installer.isBusy || installer.phase == .finished)
                } header: {
                    Text("Firmware")
                } footer: {
                    Text("Your phone stays in the Library after setup. The first boot takes a few minutes: the Apple logo appears first, then the lock screen.")
                }

                if installer.isBusy {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            ProgressView(value: installer.progress)
                                .tint(.blue)
                            HStack {
                                Text(installer.stageText)
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text("\(Int((installer.progress * 100).rounded()))%")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            Button(role: .destructive) {
                                installer.cancel()
                            } label: {
                                Label("Cancel setup", systemImage: "xmark.circle")
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text(installer.phase == .preparing ? "Preparing the disk" : "Working")
                    } footer: {
                        Text("Keep ePhone open while iPhone OS is downloaded and unpacked.")
                    }
                }

                if let error = installer.errorMessage ?? saveError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if saveError != nil, let instance = installer.createdInstance,
                           savedInstanceID != instance.id {
                            Button(action: { attemptSaveIPhone(instance) }) {
                                Label("Save the phone again", systemImage: "arrow.clockwise")
                            }
                        }
                    } header: {
                        Text("Setup stopped")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("iPhone 3G")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(installer.isBusy ? "Stop" : "Cancel") {
                        if installer.isBusy {
                            installer.cancel()
                        }
                        presentationMode.wrappedValue.dismiss()
                    }
                    .disabled(installer.phase == .finished && saveError == nil)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
        .onAppear {
            freeBytes = AppPaths.freeSpaceBytes()
            guard !didPrepare else { return }
            didPrepare = true
            name = store.uniqueName(for: "iPhone 3G 1")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            freeBytes = AppPaths.freeSpaceBytes()
        }
        .onDisappear {
            if installer.isBusy {
                installer.cancel()
            }
        }
        .onChange(of: installer.phase) { phase in
            guard phase == .finished, let instance = installer.createdInstance else { return }
            guard savedInstanceID != instance.id else { return }
            attemptSaveIPhone(instance)
        }
        .sheet(isPresented: $showPicker) {
            IPSWDocumentPicker(onPick: { url in
                showPicker = false
                startInstall(localIPSW: url)
            }, onCancel: {
                showPicker = false
            })
        }
    }

    /// Adds the finished phone to the library. When the store write fails,
    /// reload the library first: the installer already wrote instance.json in
    /// the phone folder, so a phone the store can now load counts as saved.
    /// Otherwise the error stays and the Save the phone again button retries.
    private func attemptSaveIPhone(_ instance: VirtualPhoneInstance) {
        if store.save(instance) {
            finishIPhoneSave(instance)
            return
        }
        let writeError = store.lastError
        store.reload()
        if store.instances.contains(where: { $0.id == instance.id }) {
            finishIPhoneSave(instance)
            return
        }
        saveError = writeError ?? "The phone could not be saved. Free some space and try again."
    }

    /// Ends a saved setup: closes the screen once the library is refreshed.
    private func finishIPhoneSave(_ instance: VirtualPhoneInstance) {
        savedInstanceID = instance.id
        saveError = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if let onDone = onDone {
                onDone()
            } else {
                presentationMode.wrappedValue.dismiss()
            }
        }
    }

    /// Starts setup with a unique phone name. An empty field falls back to
    /// "iPhone 3G 1" and gets a number when that name is already taken.
    private func startInstall(localIPSW: URL? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = store.uniqueName(for: trimmed.isEmpty ? "iPhone 3G 1" : trimmed)
        saveError = nil
        installer.start(name: finalName, localIPSW: localIPSW)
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

    private func fitColor(_ fit: InstallFit) -> Color {
        switch fit {
        case .short: return .orange
        case .fits: return .green
        case .unknown: return .secondary
        }
    }
}

// MARK: - Emulator screen

/// Full-screen host for the S5LBox S5L8900 machine. The screen is touchable
/// and the row below the phone holds the hardware buttons of an iPhone 3G.
struct IPhoneScreenView: View {
    let instance: VirtualPhoneInstance
    @StateObject private var engine: IPhoneEngineManager
    @Environment(\.presentationMode) private var presentationMode
    @State private var showLog = false
    @AppStorage(AppPreferences.fullScreenEmulationKey) private var fullScreenEmulation = false
    @State private var fullScreenControlsVisible = false
    @State private var activeAlert: IPhoneNotice?
    @State private var isCopyingText = false

    init(instance: VirtualPhoneInstance) {
        self.instance = instance
        _engine = StateObject(wrappedValue: IPhoneEngineManager(instance: instance))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if fullScreenEmulation {
                fullScreenBody
            } else {
                framedBody
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { engine.boot() }
        .onDisappear { engine.powerOff() }
        .sheet(isPresented: $showLog) { logSheet }
        .alert(item: $activeAlert) { notice in
            Alert(title: Text(notice.title),
                  message: Text(notice.message),
                  dismissButton: .default(Text("OK")))
        }
    }

    /// The normal layout: the screen inside a rounded phone body, with the
    /// status line, hardware buttons and Boot below it.
    private var framedBody: some View {
        VStack(spacing: 8) {
            topBar

            GeometryReader { geometry in
                let width = min(geometry.size.width - 46, (geometry.size.height - 24) * 2.0 / 3.0)
                let height = max(120, width * 3.0 / 2.0)
                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(Color(hex: "121216"))
                        .overlay(
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.7), radius: 18, x: 0, y: 8)
                    IPhoneScreenRepresentable(engine: engine)
                        .frame(width: max(80, width - 24), height: max(120, height - 24))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.6)
                        )
                }
                .frame(width: width, height: height)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            statusArea
            hardwareButtons
            powerRow
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// Full-screen emulation: the 2:3 screen fills the display with no phone
    /// body. The controls start hidden behind a small Controls handle.
    private var fullScreenBody: some View {
        ZStack {
            GeometryReader { geometry in
                let width = max(80, min(geometry.size.width, geometry.size.height * 2.0 / 3.0))
                let height = max(120, width * 3.0 / 2.0)
                IPhoneScreenRepresentable(engine: engine)
                    .frame(width: width, height: height)
                    .background(Color.black)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .ignoresSafeArea()

            if fullScreenControlsVisible {
                FullScreenScrims(topHeight: 120, bottomHeight: 200)
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { hideFullScreenControls() }

                VStack(spacing: 6) {
                    topBar
                    Spacer(minLength: 0)
                    statusArea
                    hardwareButtons
                    powerRow
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            } else {
                FullScreenControlsHandle { showFullScreenControls() }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func showFullScreenControls() {
        withAnimation(.easeInOut(duration: 0.2)) { fullScreenControlsVisible = true }
    }

    private func hideFullScreenControls() {
        withAnimation(.easeInOut(duration: 0.2)) { fullScreenControlsVisible = false }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: { presentationMode.wrappedValue.dismiss() }) {
                Image(systemName: "house.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("Home")

            VStack(alignment: .leading, spacing: 2) {
                Text(instance.name)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 6, height: 6)
                    Text("iPhone OS 3.1.3 · \(engine.state.label)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button(action: { showLog = true }) {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("Console log")

            Menu {
                Button(action: { copyScreenText() }) {
                    Label(isCopyingText ? "Copying…" : "Copy text from phone screen", systemImage: "text.viewfinder")
                }
                .disabled(engine.state != .running || !engine.hasFrame || isCopyingText)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .accessibilityLabel("More actions")
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    // MARK: - Clipboard

    /// Reads the text on the iPhone screen with on-device text recognition
    /// and puts it on the iPhone clipboard.
    private func copyScreenText() {
        guard !isCopyingText else { return }
        guard engine.state == .running, let image = engine.latestFrame() else {
            activeAlert = IPhoneNotice(title: "Copy text",
                                       message: "The phone screen is not ready yet.")
            return
        }
        isCopyingText = true
        ScreenTextRecognizer.recognize(cgImage: image) { result in
            isCopyingText = false
            switch result {
            case .success(let text):
                guard !text.isEmpty else {
                    activeAlert = IPhoneNotice(title: "Copy text",
                                               message: "No text was found on the screen.")
                    return
                }
                UIPasteboard.general.string = text
                let lines = text.split(separator: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .count
                activeAlert = IPhoneNotice(title: "Copy text",
                                           message: "Copied \(lines) line\(lines == 1 ? "" : "s") of text to the iPhone clipboard.")
            case .failure:
                activeAlert = IPhoneNotice(title: "Copy text",
                                           message: "The text on the phone screen could not be read.")
            }
        }
    }

    private var stateColor: Color {
        switch engine.state {
        case .running: return .green
        case .failed: return .red
        case .starting: return .yellow
        case .idle, .stopped: return .gray
        }
    }

    private var bootTitle: String {
        if case .failed = engine.state { return "Try Again" }
        return "Boot"
    }

    @ViewBuilder
    private var statusArea: some View {
        if let error = engine.state.errorText {
            Text(error)
                .font(.caption2)
                .foregroundColor(.orange)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
        } else if engine.state == .starting || (engine.state == .running && !engine.hasFrame) {
            Text("Booting iPhone OS. The first boot takes a few minutes; keep this screen open.")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 8)
        } else if engine.state == .running {
            Text("Slide to unlock once the lock screen appears. Press Power or Home to wake the phone after it sleeps.")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 8)
        }
    }

    private var hardwareButtons: some View {
        HStack(spacing: 10) {
            hardwareButton("Home", symbol: "house", button: S5L_IPHONE_BUTTON_HOME)
            hardwareButton("Power", symbol: "power", button: S5L_IPHONE_BUTTON_POWER)
            hardwareButton("Volume down", symbol: "speaker.minus", button: S5L_IPHONE_BUTTON_VOLUME_DOWN)
            hardwareButton("Volume up", symbol: "speaker.plus", button: S5L_IPHONE_BUTTON_VOLUME_UP)
            hardwareButton("Silent", symbol: "bell.slash", button: S5L_IPHONE_BUTTON_RINGER_SILENT)
        }
        .padding(.top, 2)
    }

    private func hardwareButton(_ label: String, symbol: String, button: Int) -> some View {
        Button(action: { engine.tap(button: button) }) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                    .frame(width: 42, height: 34)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                Text(label)
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
            }
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("\(label) button")
    }

    private var powerRow: some View {
        HStack(spacing: 8) {
            if engine.state.isActive {
                Button(action: { engine.powerOff() }) {
                    Label("Power Off", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.red.opacity(0.6)))
                }
                .buttonStyle(PlainButtonStyle())
            } else {
                Button(action: { engine.boot() }) {
                    Label(bootTitle, systemImage: "play.fill")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.9)))
                }
                .buttonStyle(PlainButtonStyle())
            }

            Button(action: { showLog = true }) {
                Label("Log", systemImage: "doc.text")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white.opacity(0.8))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.top, 2)
    }

    private var logSheet: some View {
        NavigationView {
            ScrollView {
                let text = engine.consoleText
                Text(text.isEmpty ? "The guest console is empty." : String(text.suffix(16000)))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Color(hex: "07090C").ignoresSafeArea())
            .navigationTitle("iPhone console")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { showLog = false }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
    }
}

/// Notice shown by the iPhone screen once copy-text finishes.
private struct IPhoneNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - Framebuffer view

private struct IPhoneScreenRepresentable: UIViewRepresentable {
    @ObservedObject var engine: IPhoneEngineManager

    func makeUIView(context: Context) -> IPhoneScreenUIView {
        let view = IPhoneScreenUIView(engine: engine)
        return view
    }

    func updateUIView(_ uiView: IPhoneScreenUIView, context: Context) {
        uiView.engine = engine
        uiView.refresh()
    }

    static func dismantleUIView(_ uiView: IPhoneScreenUIView, coordinator: ()) {
        uiView.stop()
    }
}

private final class IPhoneScreenUIView: UIView {
    var engine: IPhoneEngineManager
    private var displayLink: CADisplayLink?
    private var lastImage: CGImage?

    init(engine: IPhoneEngineManager) {
        self.engine = engine
        super.init(frame: .zero)
        isOpaque = true
        isMultipleTouchEnabled = false
        backgroundColor = .black
        layer.contentsGravity = .resizeAspect
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest
        layer.contents = engine.latestFrame()
        lastImage = engine.latestFrame()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func refresh() {
        if let image = engine.latestFrame(), image !== lastImage {
            layer.contents = image
            lastImage = image
        }
    }

    @objc private func tick() {
        refresh()
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: S5L_IPHONE_TOUCH_BEGAN)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: S5L_IPHONE_TOUCH_MOVED)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: S5L_IPHONE_TOUCH_ENDED)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, phase: S5L_IPHONE_TOUCH_CANCELLED)
    }

    private func send(_ touches: Set<UITouch>, phase: Int) {
        guard let touch = touches.first, bounds.width > 0, bounds.height > 0 else { return }
        let point = touch.location(in: self)
        let frameWidth = CGFloat(S5L_IPHONE_FRAME_WIDTH)
        let frameHeight = CGFloat(S5L_IPHONE_FRAME_HEIGHT)
        // The layer uses .resizeAspect, so the 320×480 screen is letterboxed
        // inside the view. Map the touch inside that fitted rect only.
        let scale = min(bounds.width / frameWidth, bounds.height / frameHeight)
        guard scale > 0 else { return }
        let fittedWidth = frameWidth * scale
        let fittedHeight = frameHeight * scale
        let originX = (bounds.width - fittedWidth) / 2
        let originY = (bounds.height - fittedHeight) / 2
        let normalizedX = min(max((point.x - originX) / fittedWidth, 0), 1)
        let normalizedY = min(max((point.y - originY) / fittedHeight, 0), 1)
        engine.sendTouch(phase: phase,
                         x: Double(normalizedX) * Double(S5L_IPHONE_FRAME_WIDTH),
                         y: Double(normalizedY) * Double(S5L_IPHONE_FRAME_HEIGHT))
    }

    deinit {
        stop()
    }
}

// MARK: - Document picker

/// Picker for a user-supplied iPhone 3G 3.1.3 IPSW. Name differs from the
/// private picker in CreatePhoneSheetView.
struct IPSWDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: (() -> Void)?

        init(onPick: @escaping (URL) -> Void, onCancel: (() -> Void)?) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel?()
        }
    }
}
