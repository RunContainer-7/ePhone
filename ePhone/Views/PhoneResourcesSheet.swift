//
//  HomeLibraryView.swift
//  ePhone
//
//  RAM editor sheet for an existing phone.
//

import SwiftUI
import UIKit

// MARK: - RAM editor

/// Changes the guest RAM of an existing phone. Every profile reads the stored
/// value through GuestResources, so the change applies to the next boot.
struct PhoneResourcesSheet: View {
    let instance: VirtualPhoneInstance
    @ObservedObject var store: LibraryStore
    @Environment(\.presentationMode) private var presentationMode

    @State private var ramMB: Int
    @State private var saveError: String?
    private let limits: GuestRAMLimits
    private let manifest: DeviceManifest?
    private let accent: Color

    init(instance: VirtualPhoneInstance, store: LibraryStore) {
        self.instance = instance
        _store = ObservedObject(wrappedValue: store)
        let loaded = DeviceManifest.load(from: instance.directoryURL)
        let limits = GuestResources.ramLimits(brand: instance.brand,
                                              manifest: loaded,
                                              gsiAttached: GSIImporter.isGSIPhone(instance))
        self.manifest = loaded
        self.limits = limits
        self.accent = BrandTheme.accent(instance.brand)
        _ramMB = State(initialValue: min(max(instance.ramMB, limits.minimumMB), limits.maximumMB))
    }

    private var clampedRAM: Int {
        min(max(ramMB, limits.minimumMB), limits.maximumMB)
    }

    private var previewResources: GuestResources {
        var preview = instance
        preview.ramMB = clampedRAM
        return GuestResources.resolve(for: preview, manifest: manifest)
    }

    private var isPlainFiles: Bool {
        manifest?.guestProfile == "plainfiles"
    }

    private var isIPhone: Bool {
        instance.brand == .iphone
    }

    private var recommendedRAM: Int {
        DeviceProfile.current().recommendedRAM(for: limits)
    }

    /// Guest memory available right now after the 512 MB iOS overhead,
    /// rounded down to 256 MB, the same cap GuestResources applies.
    private var headroomCapMB: Int {
        max(256, min(limits.maximumMB, GuestResources.headroomAvailableMB()))
    }

    private var deviceProfile: DeviceProfile {
        DeviceProfile.current()
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(hex: "07090C").ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(instance.name)
                                .font(.system(size: 20, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                            Text(instance.presetName)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Guest RAM")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundColor(.white.opacity(0.85))
                                Spacer()
                                Text(SystemMetrics.ramText(clampedRAM))
                                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                                    .foregroundColor(accent)
                            }
                            if isPlainFiles || limits.minimumMB >= limits.maximumMB {
                                Text(isPlainFiles
                                     ? "Plain files: this phone has no QEMU boot disk, so guest RAM does not apply."
                                     : (isIPhone
                                        ? "Fixed at 128 MB: iPhone OS 3 runs on the S5LBox S5L8900 machine, which has 128 MB of RAM."
                                        : "Fixed at \(SystemMetrics.ramText(limits.maximumMB)): the current iOS memory headroom leaves no other value."))
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white.opacity(0.6))
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Slider(value: Binding<Double>(get: { Double(clampedRAM) },
                                                              set: { ramMB = min(max(Int($0), limits.minimumMB), limits.maximumMB) }),
                                       in: Double(limits.minimumMB)...Double(limits.maximumMB),
                                       step: 256)
                                    .accentColor(accent)
                            }
                            Text(isIPhone
                                 ? "iPhone OS 3 uses the fixed 128 MB of RAM of the iPhone 3G's S5L8900 chip. The S5LBox engine sets this automatically."
                                 : "The guest uses this memory only while it runs. Lower values leave more memory for iOS and other apps. Recommended for this iPhone: \(SystemMetrics.ramText(recommendedRAM)). Memory headroom now: up to \(SystemMetrics.ramText(headroomCapMB)) after the 512 MB iOS overhead; a value above the headroom is not used.")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Text("\(limits.minimumMB) MB")
                                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white.opacity(0.35))
                                Spacer()
                                Text("\(limits.maximumMB) MB")
                                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white.opacity(0.35))
                            }
                            if !isPlainFiles && !isIPhone {
                                Button(action: { ramMB = recommendedRAM }) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "wand.and.stars")
                                            .font(.system(size: 10, weight: .bold))
                                        Text(clampedRAM == recommendedRAM
                                             ? "Recommended value is set"
                                             : "Use recommended: \(SystemMetrics.ramText(recommendedRAM))")
                                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                    }
                                    .foregroundColor(accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(accent.opacity(0.12)))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .disabled(clampedRAM == recommendedRAM)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.white.opacity(0.045))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                                )
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            if isPlainFiles {
                                factRow("QEMU", "Not started (plain files)")
                                factRow("Guest RAM", "Not used")
                            } else if isIPhone {
                                factRow("Engine", "S5LBox S5L8900 · fixed 128 MB RAM")
                                factRow("Stored setting", "\(instance.ramMB) MB")
                            } else {
                                factRow("QEMU will receive", "\(previewResources.ramMB) MB RAM · \(previewResources.cpuCount) cores")
                                factRow("Stored setting", "\(instance.ramMB) MB")
                                factRow("Recommended for this iPhone", "\(recommendedRAM) MB")
                                factRow("Allowed range", "\(limits.minimumMB) to \(limits.maximumMB) MB")
                            }
                            factRow("This iPhone", "\(deviceProfile.modelName) · \(deviceProfile.cpuCores) cores · \(SystemMetrics.memoryText(deviceProfile.deviceMemoryMB)) RAM")
                            factRow("Architecture", manifest?.resolvedArchitecture(for: instance.brand).displayName ?? instance.brand.architecture.displayName)
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.white.opacity(0.035))
                        )

                        if isPlainFiles {
                            Label("This phone holds plain files and does not start QEMU. A RAM change has no effect on it.", systemImage: "info.circle")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundColor(.orange.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let saveError = saveError {
                            Label(saveError, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundColor(.red.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text(isIPhone
                             ? "iPhone OS 3 runs with the iPhone 3G's fixed 128 MB of RAM. There is no RAM setting to save for this phone."
                             : "Memory is set per phone. The value you save is stored in instance.json, and at the next boot QEMU gets it as its -m argument. RAM above the iPhone headroom can make iOS stop the app, so the range is capped at the headroom.")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.35))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                }
            }
            .navigationTitle("RAM and resources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { save() }
                        .font(.system(size: 15, weight: .bold))
                        .disabled(isPlainFiles || isIPhone)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .preferredColorScheme(.dark)
    }

    private func save() {
        if store.setRAM(clampedRAM, for: instance) {
            presentationMode.wrappedValue.dismiss()
        } else {
            saveError = store.lastError ?? "The RAM setting could not be saved."
        }
    }


    private func factRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundColor(.white.opacity(0.6))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundColor(.white.opacity(0.9))
                .multilineTextAlignment(.trailing)
        }
    }
}
