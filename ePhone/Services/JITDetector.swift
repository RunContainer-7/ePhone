//
//  JITDetector.swift
//  ePhone
//
//  Detects whether executable memory (JIT) is available for the QEMU core.
//

import Foundation

/// A snapshot of the process debug and JIT state.
struct JITStatus: Equatable {
    let isActive: Bool
    let isDebugged: Bool
    let hasExecutableMemory: Bool
    let secureKernelEnabled: Bool
    let summary: String

    /// Short badge shown in the library header and the HUD.
    var badgeText: String {
        isActive ? "JIT Active — Full Speed" : "Interpreter Fallback — No JIT Needed"
    }

    /// Longer explanation shown in the info panel.
    var detailText: String {
        if isActive {
            return "The process has executable memory. QEMU runs its TCG JIT with multi-threaded translation."
        }
        return "Executable memory is locked by the kernel. ePhone loads the TCG interpreter core instead, so no JIT unlock is needed."
    }
}

/// Reads the probe implemented in QEMUBridge.m.
enum JITDetector {
    static func current() -> JITStatus {
        let raw = ephone_check_jit()
        let summaryPointer = ephone_jit_summary()
        let summary = String(cString: summaryPointer)

        return JITStatus(
            isActive: raw.jit_active != 0,
            isDebugged: raw.cs_debugged != 0,
            hasExecutableMemory: raw.executable_memory != 0,
            secureKernelEnabled: raw.secure_kernel != 0,
            summary: summary
        )
    }
}
