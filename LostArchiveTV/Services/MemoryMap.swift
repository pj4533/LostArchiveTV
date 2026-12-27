//
//  MemoryMap.swift
//  LostArchiveTV
//
//  Debug builds only: where the app's memory is, by the kind of region, read from inside the app. Tools that attach
//  to the process need rights that an unattended Mac cannot give.
//

#if DEBUG
import Darwin
import Foundation

enum MemoryMap {
    /// Kinds of regions worth a name of their own, from `mach/vm_statistics.h`.
    private static let names: [UInt32: String] = [
        0: "untagged", 1: "malloc", 2: "malloc_small", 3: "malloc_large", 4: "malloc_huge", 7: "malloc_tiny", 8: "malloc_reusable",
        9: "malloc_reused", 11: "malloc_nano", 12: "malloc_medium", 21: "iokit", 30: "stack", 33: "dylib", 41: "foundation",
        42: "coregraphics", 51: "coreanimation", 52: "cgimage", 54: "cg_data", 62: "sqlite", 68: "coreimage", 70: "imageio",
        73: "alloc_once", 74: "dispatch", 75: "accelerate", 76: "coreui", 82: "swift_runtime", 83: "swift_metadata",
        88: "iosurface", 89: "network", 90: "audio", 91: "video_bitstream", 92: "cm_xpc", 93: "cm_rpc", 94: "cm_pool",
        95: "cm_readcache", 96: "cm_crabs", 100: "ioaccelerator", 104: "colorsync",
    ]

    /// Megabytes that are written to or swapped out, for each kind of region with at least `least` of them.
    static func byKind(least: Int = 3) -> [(name: String, megabytes: Int)] {
        var pages: [UInt32: UInt64] = [:]
        var address: vm_address_t = 0
        var depth: natural_t = 0
        while true {
            var size: vm_size_t = 0
            var info = vm_region_submap_info_64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_64>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                    vm_region_recurse_64(mach_task_self_, &address, &size, &depth, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { break }
            if info.is_submap != 0 {
                depth += 1
                continue
            }
            // Memory shared with every other process is not the app's
            if info.share_mode != UInt8(SM_SHARED) && info.share_mode != UInt8(SM_TRUESHARED) || info.user_tag != 0 {
                pages[info.user_tag, default: 0] += UInt64(info.pages_dirtied) + UInt64(info.pages_swapped_out)
            }
            address += size
        }
        let page = UInt64(vm_kernel_page_size)
        return pages.map { (names[$0.key] ?? "tag\($0.key)", Int($0.value * page / 1_000_000)) }
            .filter { $0.1 >= least }.sorted { $0.1 > $1.1 }
    }

    /// What `malloc` has handed out, in MB, for each zone with at least `least`.
    static func zones(least: Int = 3) -> [(name: String, megabytes: Int)] {
        var addresses: UnsafeMutablePointer<vm_address_t>?
        var count: UInt32 = 0
        guard malloc_get_all_zones(mach_task_self_, nil, &addresses, &count) == KERN_SUCCESS, let addresses else { return [] }
        return (0..<Int(count)).compactMap { index -> (String, Int)? in
            guard let zone = UnsafeMutablePointer<malloc_zone_t>(bitPattern: addresses[index]) else { return nil }
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(zone, &statistics)
            let name = malloc_get_zone_name(zone).map { String(cString: $0) } ?? "zone\(index)"
            return (name.replacingOccurrences(of: " ", with: "_"), Int(statistics.size_in_use / 1_000_000))
        }.filter { $0.1 >= least }.sorted { $0.1 > $1.1 }
    }

    /// Logs both every few seconds when the app was started with `MEMORY_MAP=1`.
    static func startLoggingIfAsked() {
        guard ProcessInfo.processInfo.environment["MEMORY_MAP"] == "1" else { return }
        Task.detached(priority: .utility) {
            while true {
                try? await Task.sleep(for: .seconds(3))
                let kinds = byKind().map { "\($0.name):\($0.megabytes)" }.joined(separator: ",")
                let heaps = zones().map { "\($0.name):\($0.megabytes)" }.joined(separator: ",")
                SwipeMetrics.event("memory_map", ["mem": "\(MemoryGauge.footprintMB)", "kinds": kinds, "zones": heaps])
            }
        }
    }
}
#endif
