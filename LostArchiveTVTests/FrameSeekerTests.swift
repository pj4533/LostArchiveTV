//
//  FrameSeekerTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Testing
@testable import LATV

extension QueueSuites {
/// The picture that follows a finger on the trim screen, with a real player
@MainActor
struct FrameSeekerTests {
    /// What was asked of the player, and how many seeks ran at the same time
    @MainActor
    private final class Record {
        var running = 0
        var most = 0
        var seeks: [(time: Double, isExact: Bool)] = []
    }

    private func makePlayer() async throws -> AVPlayer {
        let player = AVPlayer(url: try await QueueTestClips.shared.clip(seconds: 30))
        #expect(await eventually { player.currentItem?.status == .readyToPlay })
        return player
    }

    private func makeSeeker(_ player: AVPlayer, _ record: Record) -> FrameSeeker {
        FrameSeeker(seek: { time, tolerance, done in
            record.running += 1
            record.most = max(record.most, record.running)
            record.seeks.append((time.seconds, tolerance == .zero))
            player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { isFinished in
                Task { @MainActor in
                    record.running -= 1
                    done(isFinished)
                }
            }
        }, giveUp: { player.currentItem?.cancelPendingSeeks() })
    }

    @Test(arguments: [0.05, 2.0])
    func quickFinger_endsExactlyOnTheLastPicture(secondsPerPoint: Double) async throws {
        // Arrange
        let player = try await makePlayer(), record = Record()
        let seeker = makeSeeker(player, record)

        // Act - sixty times in a second, and then it rests without letting go
        for step in 1...60 {
            seeker.show(Double(step) * 0.41, moving: true, secondsPerPoint: secondsPerPoint)
            try await Task.sleep(for: .milliseconds(16))
        }

        // Assert
        #expect(await eventually { abs(player.currentTime().seconds - 24.6) < 0.002 && record.running == 0 && record.seeks.last?.isExact == true })
        #expect(record.most == 1 && record.seeks.count > 5)
        #expect(record.seeks.contains { !$0.isExact } == (secondsPerPoint > 1))
    }

    @Test
    func lettingGo_isExactAtOnce() async throws {
        let player = try await makePlayer(), record = Record()
        let seeker = makeSeeker(player, record)
        seeker.show(5, moving: true, secondsPerPoint: 30)
        seeker.show(17.23, moving: false, secondsPerPoint: 30)
        #expect(await eventually { abs(player.currentTime().seconds - 17.23) < 0.002 })
        #expect(record.seeks.map(\.isExact) == [false, true])
    }

    @Test
    func stoppedSeeker_leavesThePlayerAlone() async throws {
        let player = try await makePlayer(), record = Record()
        let seeker = makeSeeker(player, record)
        seeker.show(5, moving: true, secondsPerPoint: 30)
        seeker.show(17, moving: true, secondsPerPoint: 30)
        seeker.stop()
        await always("no more seeks", for: 0.4) { record.seeks.count == 1 }
        seeker.show(8, moving: false, secondsPerPoint: 0)
        #expect(await eventually { abs(player.currentTime().seconds - 8) < 0.002 })
    }
}
}
