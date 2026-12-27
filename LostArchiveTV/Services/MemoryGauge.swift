//
//  MemoryGauge.swift
//  LostArchiveTV
//

import Darwin
import os

/// The memory of the app, as the system counts it when it decides which app to stop.
enum MemoryGauge {
    /// Memory in use, in MB. 0 when the system does not say.
    static var footprintMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : 0
    }

    /// What the app may still take, in MB. 0 means unknown, as in the simulator.
    static var availableMB: Int { os_proc_available_memory() / 1_000_000 }
}
