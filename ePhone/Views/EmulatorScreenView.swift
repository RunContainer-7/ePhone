//
//  EmulatorScreenView.swift
//  ePhone
//
//  Full screen emulator: device bezel, live framebuffer, HUD and boot log.
//

import SwiftUI
import UIKit

struct EmulatorScreenView: View {
    @StateObject private var engine: QEMUEngineManager
    @Environment(\.presentationMode) private var presentationMode

    @State private var showBootLog = false
    @State private var showJITDetails = false

    init(instance: VirtualPhoneInstance) {
        _engine = StateObject(wrappedValue: QEMUEngineManager(instance: instance))
    }

    private var brand: PhoneBrand { engine.instance.brand }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                topBar
                emulatorStage
                bottomBar
            }
        }
        .onAppear {
            engine.boot()
        }
        .onDisappear {
            engine.powerOff()
        }
        .sheet(isPresented: $showBootLog) {
            BootLogSheet(engine: engine)
        }
        .sheet(isPresented: $showJITDetails) {
            JITStatusSheet(status: engine.jitStatus)
        }
    }

    private var background: some View {
        ZStack {
            Color(hex: "05070A")
            RadialGradient(colors: [
                BrandTheme.accent(brand).opacity(0.20),
                Color.clear
            ], center: .top, startRadius: 10, endRadius: 520)
            LinearGradient(colors: [
                Color.clear,
                Color.black.opacity(0.65)
            ], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: { presentationMode.wrappedValue.dismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PlainButtonStyle())

            VStack(alignment: .leading, spacing: 2) {
                Text(engine.instance.name)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 6, height: 6)
                    Text(engine.state.label)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                    Text("· \(engine.instance.presetName)")
                        .font(.system(size: 10, weight: .regular, design: .rounded))
                        .foregroundColor(.white.opacity(0.35))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button(action: { engine.refreshJITStatus() }) {
                HStack(spacing: 4) {
                    Image(systemName: engine.jitStatus.isActive ? "bolt.fill" : "tortoise.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text(engine.jitStatus.isActive ? "JIT" : "TCG")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                }
                .foregroundColor(engine.jitStatus.isActive ? .green : .orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(PlainButtonStyle())

            Menu {
                Button(action: { showBootLog = true }) {
                    Label("Boot Log", systemImage: "text.alignleft")
                }
                Button(action: { showJITDetails = true }) {
                    Label("JIT Details", systemImage: "bolt.horizontal")
                }
                Button(action: { engine.saveSnapshot() }) {
                    Label("Save Snapshot", systemImage: "square.and.arrow.down")
                }
                Button(action: { engine.loadSnapshot() }) {
                    Label("Load Snapshot", systemImage: "arrow.counterclockwise")
                }
                Divider()
                Button(action: { restart() }) {
                    Label("Restart", systemImage: "arrow.triangle.2.circlepath")
                }
                Button(role: .destructive, action: { engine.powerOff() }) {
                    Label("Power Off", systemImage: "power")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var emulatorStage: some View {
        ZStack(alignment: .top) {
            DeviceBezelView(brand: brand, engine: engine, onButton: { button, isDown in
                engine.send(button: button, isDown: isDown)
            }) {
                EmulatorDisplayView(engine: engine)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            EmulatorHUDPill(engine: engine)
                .padding(.top, -2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            infoChip(icon: "memorychip", text: "\(engine.instance.ramMB) MB")
            infoChip(icon: "internaldrive", text: "\(engine.instance.storageGB) GB")
            infoChip(icon: "cpu", text: brand.architecture.displayName)
            Spacer(minLength: 4)

            if engine.state.isActive {
                Button(action: { engine.powerOff() }) {
                    Label("Power Off", systemImage: "power")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.red.opacity(0.65)))
                }
                .buttonStyle(PlainButtonStyle())
            } else {
                Button(action: { engine.boot() }) {
                    Label("Boot", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(BrandTheme.accent(brand)))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(engine.state == .preparing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var stateColor: Color {
        switch engine.state {
        case .running: return .green
        case .failed: return .red
        case .stopped, .idle: return .gray
        default: return .yellow
        }
    }

    private func infoChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
            Text(text)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
        }
        .foregroundColor(.white.opacity(0.5))
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.05)))
    }

    private func restart() {
        engine.powerOff()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
            if !engine.state.isActive {
                engine.boot()
            }
        }
    }
}

// MARK: - Boot log

struct BootLogSheet: View {
    @ObservedObject var engine: QEMUEngineManager
    @Environment(\.presentationMode) private var presentationMode

    init(engine: QEMUEngineManager) {
        _engine = ObservedObject(wrappedValue: engine)
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(hex: "07090C").ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if engine.logLines.isEmpty {
                            Text("No log lines yet.")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.white.opacity(0.4))
                        } else {
                            ForEach(Array(engine.logLines.indices), id: \.self) { index in
                                Text(engine.logLines[index])
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.75))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            }
            .navigationTitle("Boot Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Copy") {
                        UIPasteboard.general.string = engine.logText
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
