import Testing
import AVFoundation
@testable import LATV

@MainActor
struct BufferingMonitorTests {
    
    private func expectDefaults(_ monitor: BufferingMonitor) {
        #expect(monitor.bufferProgress == 0)
        #expect(monitor.bufferSeconds == 0)
        #expect(monitor.bufferState == .unknown)
        #expect(!monitor.isActivelyBuffering)
        #expect(!monitor.isPlaybackLikelyToKeepUp)
        #expect(monitor.bufferFillRate == 0)
    }
    
    /// A monitor that has seen the whole 20 second test video get buffered
    private func bufferedMonitor() async throws -> (BufferingMonitor, AVPlayer) {
        let player = AVPlayer(url: try await TestMedia.video())
        let monitor = BufferingMonitor()
        monitor.startMonitoring(player)
        try #require(await eventually { monitor.bufferSeconds > TestMedia.duration - 1 })
        return (monitor, player)
    }
    
    @Test
    func newMonitor_hasDefaultValues() {
        expectDefaults(BufferingMonitor())
    }
    
    @Test
    func startMonitoring_reportsTheBufferedVideo() async throws {
        let (monitor, _) = try await bufferedMonitor()
        
        // 20 of the 30 seconds that count as a full buffer
        #expect(abs(monitor.bufferSeconds - 20) < 1)
        #expect(abs(monitor.bufferProgress - monitor.bufferSeconds / 30) < 0.001)
        #expect(monitor.bufferState == BufferState.from(seconds: monitor.bufferSeconds))
        #expect(monitor.bufferState.isReady)
    }
    
    @Test
    func stopMonitoring_resetsAllValues() async throws {
        let (monitor, _) = try await bufferedMonitor()
        
        monitor.stopMonitoring()
        
        expectDefaults(monitor)
    }
    
    @Test
    func startMonitoring_playerWithoutItem_dropsThePreviousValues() async throws {
        let (monitor, _) = try await bufferedMonitor()
        
        monitor.startMonitoring(AVPlayer())
        
        expectDefaults(monitor)
    }
    
    @Test
    func monitor_isReleasedWhileMonitoring() async throws {
        weak var released: BufferingMonitor?
        let player = AVPlayer(url: try await TestMedia.video())
        do {
            let monitor = BufferingMonitor()
            released = monitor
            monitor.startMonitoring(player)
        }
        
        #expect(await eventually { released == nil })
    }
    
    // MARK: - Fill Rate
    
    @Test(arguments: [
        (12.0, 2.0),    // 2 s ago there were 8 s
        (4.0, -2.0),
        (8.05, 0.0)     // below the threshold for a change
    ])
    func fillRate_isTheChangePerSecond(buffer: Double, expected: Double) {
        let monitor = BufferingMonitor()
        monitor.lastBufferSeconds = 8
        monitor.lastBufferUpdate = Date(timeIntervalSinceNow: -2)
        
        monitor.updateFillRate(currentBuffer: buffer)
        
        #expect(abs(monitor.bufferFillRate - expected) < 0.1)
    }
    
    @Test
    func fillRate_ignoresUpdatesInQuickSuccession() {
        let monitor = BufferingMonitor()
        monitor.updateFillRate(currentBuffer: 1)
        
        monitor.updateFillRate(currentBuffer: 20)
        
        #expect(monitor.bufferFillRate == 0)
        #expect(monitor.lastBufferSeconds == 1)
    }
}
