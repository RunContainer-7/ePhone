//
//  JITDetector.swift
//  ePhone
//
//  Detects whether executable memory (JIT) is available for the QEMU core and
//  reads the signature state that StikDebug needs.
//

import Foundation

/// A snapshot of the process debug, JIT and signing state.
struct JITStatus: Equatable {
    let isActive: Bool
    let isDebugged: Bool
    let hasExecutableMemory: Bool
    let secureKernelEnabled: Bool
    let summary: String
    let signing: SigningInfo

    /// Short badge shown in the library and the HUD.
    var badgeText: String {
        isActive ? "JIT ON" : "JIT OFF"
    }

    /// Plain heading used by the JIT sheet.
    var titleText: String {
        isActive ? "JIT is ON" : "JIT is OFF"
    }

    var subtitleText: String {
        if isActive {
            return "W^X lifted — full speed"
        }
        if isDebugged {
            return "Debugger attached — JIT still off"
        }
        return "No JIT — slower interpreter mode"
    }

    /// Longer explanation shown in the info panel.
    var detailText: String {
        if isActive {
            return "The system allows executable memory for this process. A QEMU core can use its fast translator."
        }
        if isDebugged {
            return "A debugger is attached, but W^X is still enforced. In StikDebug, turn on JIT for ePhone, then tap Check again. Without JIT, use an interpreter core."
        }
        if signing.isDevelopmentSigned {
            return "The app is signed for development, but no debugger is attached. StikDebug can attach and turn JIT on."
        }
        return "The system blocks executable memory. ePhone can only load an interpreter core, if one is installed. To use JIT, install the app with a development certificate and attach StikDebug."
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
            summary: summary,
            signing: SigningInfo.current()
        )
    }
}
