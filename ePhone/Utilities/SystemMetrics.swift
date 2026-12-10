//
//  SystemMetrics.swift
//  ePhone
//
//  App-level memory statistics for the emulator HUD.
//

import Foundation
import Darwin

enum SystemMetrics {
    /// Resident memory footprint of the app in megabytes.
    static func residentMemoryMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return 0
        }
        return Int(info.phys_footprint / 1_048_576)
    }

    /// Formats a megabyte value as a short string.
    static func memoryText(_ megabytes: Int) -> String {
        if megabytes >= 1024 {
            let gigabytes = Double(megabytes) / 1024.0
            return String(format: "%.1f GB", gigabytes)
        }
        return "\(megabytes) MB"
    }
}
