//
//  SoundMeter.swift
//  LostArchiveTVTests
//

import AVFoundation
import CoreMedia
import MediaToolbox
import os

/// Listens to what a player sends to the loudspeaker, after its volume. So that nobody else has to hear it, the player is as good as
/// silent, and the meter makes up for that. A volume of 0 would leave nothing to measure.
///
/// Films in fragments can be listened to only since iOS 27.
@available(iOS 27.0, macOS 27.0, *)
final class SoundMeter: Sendable {
    private struct State {
        var peak: Float = 0
        var isPlain = false
    }

    static let volume: Float = 0.01
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// The loudest moment so far, in decibels below full scale.
    var level: Double { 20 * log10(Double(max(state.withLock { $0.peak }, 0.000_001))) }

    init(_ item: AVPlayerItem) throws {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { Unmanaged<SoundMeter>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { tap, _, format in
                Unmanaged<SoundMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, count, _, buffers, countOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, count, buffers, flagsOut, nil, countOut) == noErr else { return }
                Unmanaged<SoundMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .listen(UnsafeMutableAudioBufferListPointer(buffers), countOut.pointee)
            })
        var tap: MTAudioProcessingTap?
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
        let status = MTAudioProcessingTapCreateWithPreferredFormat(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, format?.formatDescription, &tap)
        guard status == noErr, let tap else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let parameters = AVMutableAudioMixInputParameters()
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    private func prepare(_ format: AudioStreamBasicDescription) {
        state.withLock { $0.isPlain = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32 }
    }

    private func listen(_ buffers: UnsafeMutableAudioBufferListPointer, _ count: Int) {
        guard let buffer = buffers.first, let data = buffer.mData, count > 0 else { return }
        let step = max(1, Int(buffer.mNumberChannels))
        // The data belongs to this call and is not used after it
        state.withLockUnchecked { state in
            guard state.isPlain else { return }
            let samples = data.assumingMemoryBound(to: Float.self)
            for index in 0..<min(count, Int(buffer.mDataByteSize) / 4 / step) {
                state.peak = max(state.peak, abs(samples[index * step]) / Self.volume)
            }
        }
    }
}

/// Finds the moments at which tones begin, from the sound that a film in fragments gives to its player. The meter cannot tell them:
/// it hears everything a fifth of a second early or late.
///
/// It works on a thread of its own, because a player decodes seconds ahead in one go, and the main thread has to look at pictures.
@available(iOS 27.0, macOS 27.0, *)
final class ToneFinder: Sendable {
    private let found = OSAllocatedUnfairLock(initialState: [Double]())
    private let work: Task<Void, Never>

    /// In the time of the player.
    var tones: [Double] { found.withLock { $0 } }

    init(_ item: AVPlayerItem) {
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)?.formatDescription
        let output = AVPlayerItemSampleBufferOutput(configuration: configuration), found = found
        item.add(output)
        work = Task.detached {
            var quiet = 0
            while !Task.isCancelled {
                while let next = output.nextAvailableSampleBuffer() {
                    let tones = next.sampleBuffer.withUnsafeSampleBuffer { Self.tones(in: $0, after: &quiet) }
                    found.withLock { $0 += tones }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    deinit { work.cancel() }

    private static func tones(in buffer: CMSampleBuffer, after quiet: inout Int) -> [Double] {
        guard let bytes = try? CMSampleBufferGetDataBuffer(buffer)?.dataBytes(), let format = CMSampleBufferGetFormatDescription(buffer),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee, stream.mBytesPerFrame == 4,
              stream.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return [] }
        let start = CMSampleBufferGetOutputPresentationTimeStamp(buffer).seconds
        var tones: [Double] = []
        bytes.withUnsafeBytes { raw in
            for index in 0..<raw.count / 4 {
                quiet += 1
                guard abs(raw.loadUnaligned(fromByteOffset: index * 4, as: Float.self)) > 0.1 else { continue }
                if Double(quiet) > stream.mSampleRate / 4 { tones.append(start + Double(index) / stream.mSampleRate) }
                quiet = 0
            }
        }
        return tones
    }
}
