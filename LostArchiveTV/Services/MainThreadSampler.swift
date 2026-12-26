//
//  MainThreadSampler.swift
//  LostArchiveTV
//
//  Debug builds only: says what the main thread is doing while it answers nobody, from inside the app. A swipe or a
//  tap waits that long. Tools that attach to the process need rights that an unattended Mac cannot give.
//

#if DEBUG && arch(arm64)
import Darwin
import Foundation
import Synchronization

enum MainThreadSampler {
    private static let depth = 56
    /// When the main thread last answered, as the time of the question.
    private static let answered = Mutex(0.0)

    /// Logs the stack of the main thread whenever it has not answered for `patience` seconds, if the app was started with
    /// `MAIN_STALLS=1`. Call it on the main thread.
    static func startIfAsked(patience: Double = 0.25) {
        guard ProcessInfo.processInfo.environment["MAIN_STALLS"] == "1", Thread.isMainThread else { return }
        let main = mach_thread_self()
        answered.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        Thread.detachNewThread {
            // Nothing may be allocated while the main thread is stopped: it may hold the lock of the allocator
            var frames = [UInt](repeating: 0, count: depth)
            var lastReport = 0.0
            while true {
                let asked = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async { answered.withLock { $0 = max($0, asked) } }
                usleep(50_000)
                let now = ProcessInfo.processInfo.systemUptime
                let silent = now - answered.withLock { $0 }
                guard silent > patience, now - lastReport > 0.2 else { continue }
                lastReport = now
                let count = frames.withUnsafeMutableBufferPointer { capture(main, into: $0) }
                let names = frames.prefix(count).map(name).joined(separator: "<")
                SwipeMetrics.event("main_stalled", ["ms": "\(Int(silent * 1000))", "stack": names])
            }
        }
    }

    /// The return addresses of a thread, innermost first.
    private static func capture(_ thread: thread_t, into frames: UnsafeMutableBufferPointer<UInt>) -> Int {
        guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(thread) }
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &size) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        frames[0] = UInt(state.__pc)
        var count = 1, frame = UInt(state.__fp)
        while count < frames.count, frame != 0, frame % 8 == 0, let pointer = UnsafePointer<UInt>(bitPattern: frame) {
            let next = pointer[0]
            frames[count] = pointer[1]
            count += 1
            // The stack grows downwards, so every caller is above
            guard next > frame else { break }
            frame = next
        }
        return count
    }

    private static func name(_ address: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else { return "?" }
        let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
        return "\(image)`\(info.dli_sname.map { String(cString: $0) } ?? "?")"
    }
}
#endif
