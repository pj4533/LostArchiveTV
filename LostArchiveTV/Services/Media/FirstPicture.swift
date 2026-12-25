//
//  FirstPicture.swift
//  LostArchiveTV
//

import AVFoundation
import VideoToolbox

/// The first picture of a video at some place, decoded without a player. A page can show it before AVPlayer has anything, and it
/// proves that this device can decode the video.
struct FirstPicture: @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// VideoToolbox has nothing for this kind. AVPlayer can still have: it plays MPEG-4 Part 2, for example.
        case noDecoder(OSStatus)
        /// There is a decoder, and it could not make a picture of these bytes.
        case notDecoded(OSStatus)
    }

    let image: CGImage
    /// The size in which it is meant to be seen, before `transform`. Pixels need not be square.
    let size: CGSize
    /// How the film wants its pictures turned.
    let transform: CGAffineTransform
    /// When it is shown, in the time of the player.
    let seconds: Double

    /// - Parameters:
    ///   - entry: the description of the pictures, as in `SampleEntry.box`.
    ///   - header: the box `tkhd` of the track.
    static func decode(_ sample: Data, entry: Data, header: Data, seconds: Double) async throws -> FirstPicture {
        // Decoding blocks its thread for some milliseconds
        try await Task.detached(priority: .userInitiated) {
            let format = try format(entry)
            let buffer = try decode(sample, format)
            var image: CGImage?
            let status = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            guard let image else { throw Failure.notDecoded(status) }
            return FirstPicture(image: image, size: CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true),
                                transform: transform(header), seconds: seconds)
        }.value
    }

    private static func format(_ entry: Data) throws -> CMVideoFormatDescription {
        var format: CMVideoFormatDescription?
        let status = entry.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return OSStatus(kCMFormatDescriptionBridgeError_InvalidParameter) }
            return CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(
                allocator: nil, bigEndianImageDescriptionData: base, size: entry.count, stringEncoding: CFStringGetSystemEncoding(),
                flavor: .isoFamily, formatDescriptionOut: &format)
        }
        guard let format else { throw Failure.noDecoder(status) }
        return format
    }

    private static func decode(_ sample: Data, _ format: CMVideoFormatDescription) throws -> CVPixelBuffer {
        var session: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: nil,
                                                   outputCallback: nil, decompressionSessionOut: &session)
        guard let session else { throw Failure.noDecoder(created) }
        defer { VTDecompressionSessionInvalidate(session) }

        var block: CMBlockBuffer?, buffer: CMSampleBuffer?, size = sample.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, size > 0 else { throw Failure.notDecoded(kCMBlockBufferNoErr) }
        sample.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        }
        let made = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                             sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer)
        guard let buffer else { throw Failure.notDecoded(made) }

        let result = Decoded()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: buffer, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            result.set(status, image)
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard status == noErr, let image = result.image else { throw Failure.notDecoded(status == noErr ? result.status : status) }
        return image
    }

    private final class Decoded: @unchecked Sendable {
        private let lock = NSLock()
        private var found: (status: OSStatus, image: CVPixelBuffer?) = (noErr, nil)

        func set(_ status: OSStatus, _ image: CVPixelBuffer?) { lock.withLock { found = (status, image) } }
        var image: CVPixelBuffer? { lock.withLock { found.image } }
        var status: OSStatus { lock.withLock { found.status } }
    }

    /// The matrix in `tkhd`, as numbers with 16 bits behind the point.
    private static func transform(_ header: Data) -> CGAffineTransform {
        let bytes = MP4Bytes(header)
        guard let version = try? bytes.u8(8) else { return .identity }
        let start = version == 1 ? 60 : 48
        let values = [0, 4, 12, 16, 24, 28].compactMap { (try? bytes.i32(start + $0)).map { CGFloat($0) / 65_536 } }
        guard values.count == 6, values[0] * values[3] != values[1] * values[2] else { return .identity }
        return CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
    }
}
