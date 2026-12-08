//
//  JITStatusView.swift
//  ePhone
//
//  Explains the current acceleration mode.
//

import SwiftUI

struct JITStatusSheet: View {
    let status: JITStatus
    @Environment(\.presentationMode) private var presentationMode

    init(status: JITStatus) {
        self.status = status
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill((status.isActive ? Color.green : Color.orange).opacity(0.16))
                                .frame(width: 48, height: 48)
                            Image(systemName: status.isActive ? "bolt.fill" : "tortoise.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(status.isActive ? .green : .orange)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(status.isActive ? "JIT Active" : "Interpreter Fallback")
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                            Text(status.isActive ? "Full speed TCG translation" : "No JIT needed")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }

                    Text(status.detailText)
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 0) {
                        checkRow(title: "Debugger attached (CS_DEBUGGED)",
                                 value: status.isDebugged)
                        Divider().background(Color.white.opacity(0.08))
                        checkRow(title: "Executable memory available",
                                 value: status.hasExecutableMemory)
                        Divider().background(Color.white.opacity(0.08))
                        checkRow(title: "Secure kernel enabled",
                                 value: status.secureKernelEnabled,
                                 goodValue: false)
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.7))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("PROBE SUMMARY")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(1.4)
                            .foregroundColor(.white.opacity(0.35))
                        Text(status.summary)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("HOW IT WORKS")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(1.4)
                            .foregroundColor(.white.opacity(0.35))
                        Text("ePhone probes executable memory at launch. With an attached debugger (StikDebug, Xcode or a sideload tool that lifts W^X) it loads the JIT build of the QEMU core and uses multi-threaded TCG. Without JIT it loads the portable TCG interpreter core, so the app still runs without any entitlement.")
                            .font(.system(size: 12, weight: .regular, design: .rounded))
                            .foregroundColor(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
            }
            .background(Color(hex: "07090C").ignoresSafeArea())
            .navigationTitle("Acceleration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func checkRow(title: String, value: Bool, goodValue: Bool = true) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.75))
            Spacer()
            Image(systemName: value == goodValue ? "checkmark.circle.fill" : "minus.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(value == goodValue ? .green : .orange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
