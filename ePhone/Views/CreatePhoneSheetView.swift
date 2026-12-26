//
//  CreatePhoneSheetView.swift
//  ePhone
//
//  Platform chooser for New ePhone. Every tile opens a full-screen setup
//  screen: the iPhone 3G setup for the iPhone tile and the shared brand setup
//  for every other tile.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CreatePhoneSheetView: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.presentationMode) private var presentationMode

    @State private var setupBrand: PhoneBrand?
    @State private var activeSheet: CreateSheet?
    @State private var closeAfterSetup = false
    @State private var freeBytes: Int64 = 0

    private var accent: Color { BrandTheme.accent(.quantumOS) }

    init(store: LibraryStore) {
        _store = ObservedObject(wrappedValue: store)
    }

    var body: some View {
        NavigationView {
            ZStack {
                background
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        platformSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                }
            }
            .navigationTitle("New ePhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
        .onAppear {
            freeBytes = AppPaths.freeSpaceBytes()
            // The screenshot job can open one tile's setup screen (Xubit,
            // the first tile) after the chooser has finished sliding in.
            if ScreenshotMode.screen == "setup" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    setupBrand = .quantumOS
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            freeBytes = AppPaths.freeSpaceBytes()
        }
        .fullScreenCover(item: $setupBrand, onDismiss: {
            // The tile setup finished. Close the chooser only after the cover
            // has fully gone, so the second dismissal is never dropped.
            freeBytes = AppPaths.freeSpaceBytes()
            if closeAfterSetup {
                closeAfterSetup = false
                presentationMode.wrappedValue.dismiss()
            }
            closeAfterSetup = false
        }) { brand in
            Group {
                if brand.opensIPhoneSetup {
                    IPhoneSetupView(store: store) { finishSetup() }
                } else {
                    BrandSetupView(store: store, brand: brand) { finishSetup() }
                }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .rules:
                FirmwareRulesView()
            case .realSystems:
                RealSystemsView(selectedBrand: .quantumOS)
            }
        }
    }

    private var background: some View {
        ZStack {
            Color(hex: "07090C")
            RadialGradient(colors: [accent.opacity(0.18), Color.clear],
                           center: .topTrailing, startRadius: 10, endRadius: 520)
        }
        .ignoresSafeArea()
    }

    // MARK: - Platform chooser

    private var platformSection: some View {
        section("Platform") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 9)], spacing: 9) {
                ForEach(PhoneBrand.allCases) { brand in
                    brandTile(brand: brand)
                }
            }
            Text("Tap a tile to set up its phone. Fit badges use the free space on this iPhone now.")
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.4))

            Button(action: { activeSheet = .rules }) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.cyan.opacity(0.13))
                            .frame(width: 30, height: 30)
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.cyan.opacity(0.85))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Image rules")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.9))
                        Text("What ePhone can host, link, or read from your device.")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.3))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.cyan.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.cyan.opacity(0.14), lineWidth: 0.7)
                        )
                )
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: { activeSheet = .realSystems }) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.orange.opacity(0.13))
                            .frame(width: 30, height: 30)
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.orange.opacity(0.85))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Real systems")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.9))
                        Text("Where One UI, HyperOS, Fire OS, HarmonyOS and Windows Phone live.")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.3))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.orange.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.orange.opacity(0.14), lineWidth: 0.7)
                        )
                )
            }
            .buttonStyle(PlainButtonStyle())
        }
    }

    private func brandTile(brand: PhoneBrand) -> some View {
        let isAvailable = brand.hasShippedCore || brand.opensIPhoneSetup
        let fit = InstallFit.check(brand: brand, freeBytes: freeBytes)
        return Button(action: {
            guard isAvailable else { return }
            setupBrand = brand
        }) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(BrandTheme.accent(brand).opacity(0.13))
                        .frame(width: 32, height: 32)
                    Image(systemName: brand.symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(BrandTheme.accent(brand))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(brand.displayName)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(isAvailable ? brand.platformLine : "Core not in this build")
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .foregroundColor(isAvailable ? .white.opacity(0.4) : .orange.opacity(0.85))
                        .lineLimit(1)
                    if isAvailable, let fitText = fit.text {
                        Text(fitText)
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundColor(fitColor(fit))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                Spacer(minLength: 0)
                if isAvailable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.35))
                } else {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.orange.opacity(0.75))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.07), lineWidth: 0.7)
            )
            .opacity(isAvailable ? 1 : 0.55)
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!isAvailable)
    }

    // MARK: - Helpers

    private func fitColor(_ fit: InstallFit) -> Color {
        switch fit {
        case .short: return .orange.opacity(0.95)
        case .fits: return .green.opacity(0.95)
        case .unknown: return .white.opacity(0.4)
        }
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.white.opacity(0.35))
            content()
        }
    }

    private func finishSetup() {
        // The setup cover may already be gone (for example the user tapped
        // Cancel in the last second). Only arm the chooser close while the
        // cover is still presented, so the flag can never go stale.
        guard setupBrand != nil else { return }
        closeAfterSetup = true
        setupBrand = nil
    }
}

private enum CreateSheet: String, Identifiable {
    case rules
    case realSystems

    var id: String { rawValue }
}

struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        controller.allowsMultipleSelection = false
        controller.shouldShowFileExtensions = true
        controller.delegate = context.coordinator
        return controller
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
