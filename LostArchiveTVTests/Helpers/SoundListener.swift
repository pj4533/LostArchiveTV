//
//  SoundListener.swift
//  LostArchiveTVTests
//

import AVFoundation
import CoreMedia
import os

/// Listens to what a player makes of the sound of a film in fragments: how loud it is, and when tones begin.
///
/// Before iOS 27 nothing gives apps the sound of such a film. A tap on the whole mix (also from iOS 27) hears the same on a Mac and
/// nothing in a simulator, and a player with a tap does not move after a pause at double speed.
///
/// It works on a thread of its own, because a player decodes seconds ahead in one go, and the main thread has to look at pictures.
@available(iOS 27.0, macOS 27.0, *)
final class SoundListener: Sendable {
    private struct Heard {
        var tones: [Double] = []
        var peak: Float = 0
    }

    private let heard = OSAllocatedUnfairLock(initialState: Heard())
    private let work: Task<Void, Never>

    /// When tones began, in the time of the player. The player decodes ahead, so they can lie in the future.
    var tones: [Double] { heard.withLock { $0.tones } }
    /// The loudest moment, in decibels below full scale.
    var level: Double { 20 * log10(Double(max(heard.withLock { $0.peak }, 1e-6))) }

    init(_ item: AVPlayerItem) {
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)?.formatDescription
        let output = AVPlayerItemSampleBufferOutput(configuration: configuration), heard = heard
        item.add(output)
        work = Task.detached {
            var quiet = 0
            while !Task.isCancelled {
                while let next = output.nextAvailableSampleBuffer() {
                    let new = next.sampleBuffer.withUnsafeSampleBuffer { Self.listen(to: $0, after: &quiet) }
                    heard.withLock {
                        $0.tones += new.tones
                        $0.peak = max($0.peak, new.peak)
                    }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    deinit { work.cancel() }

    private static func listen(to buffer: CMSampleBuffer, after quiet: inout Int) -> Heard {
        var heard = Heard()
        guard let bytes = try? CMSampleBufferGetDataBuffer(buffer)?.dataBytes(), let format = CMSampleBufferGetFormatDescription(buffer),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee, stream.mBytesPerFrame == 4,
              stream.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return heard }
        let start = CMSampleBufferGetOutputPresentationTimeStamp(buffer).seconds
        bytes.withUnsafeBytes { raw in
            for index in 0..<raw.count / 4 {
                quiet += 1
                let value = abs(raw.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                heard.peak = max(heard.peak, value)
                guard value > 0.1 else { continue }
                if Double(quiet) > stream.mSampleRate / 4 { heard.tones.append(start + Double(index) / stream.mSampleRate) }
                quiet = 0
            }
        }
        return heard
    }
}
