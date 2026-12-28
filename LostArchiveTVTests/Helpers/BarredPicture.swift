//
//  BarredPicture.swift
//  LostArchiveTVTests
//

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LATV

/// A bright picture somewhere in a black file, like that of a wide film in an old television format.
struct BarredPicture: Sendable {
    var file = CGSize(width: 640, height: 360)
    /// Counted from the top left.
    var picture = CGRect(x: 0, y: 53, width: 640, height: 254)
    /// How bright the bars are, from 0 to 255.
    var bars = 0
    /// How bright the picture is, at its darker end.
    var light = 120
    /// White things anywhere in the file.
    var marks: [CGRect] = []
    /// Single pixels up to so bright, all over the bars.
    var noise = 0
    /// A mark that a film has from this second on.
    var late: Late?

    struct Late: Sendable {
        var mark: CGRect, from: Int
    }

    /// BlackWidow1954 of the Archive.
    static let letterbox = BarredPicture()
    /// An old film in a wide file.
    static let pillarboxed = BarredPicture(picture: CGRect(x: 80, y: 0, width: 480, height: 360))
    static let whole = BarredPicture(picture: CGRect(x: 0, y: 0, width: 640, height: 360))
    static let text = CGRect(x: 200, y: 322, width: 240, height: 16)

    /// The same with something else.
    func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    private static func grey(_ value: Int) -> CGColor {
        let part = CGFloat(value) / 255
        return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [part, part, part, 1]) ?? CGColor(gray: part, alpha: 1)
    }

    /// - Parameter turn: changes the brightness a little, so that a film has something to store.
    func draw(in context: CGContext, turn: Int = 0) {
        // The first line is the top
        context.translateBy(x: 0, y: file.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(Self.grey(bars))
        context.fill(CGRect(origin: .zero, size: file))
        if noise > 0 {
            for index in 0..<Int(file.width * file.height / 7) {
                context.setFillColor(Self.grey((index * 31 + turn) % (noise + 1)))
                context.fill(CGRect(x: index * 7 % Int(file.width), y: index * 7 / Int(file.width), width: 1, height: 1))
            }
        }
        for stripe in 0..<8 {
            context.setFillColor(Self.grey(min(255, light + (stripe * light / 8 + turn) % max(1, light))))
            context.fill(CGRect(x: picture.minX + picture.width * CGFloat(stripe) / 8, y: picture.minY, width: picture.width / 8, height: picture.height))
        }
        context.setFillColor(Self.grey(255))
        marks.forEach { context.fill($0) }
    }

    func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: Int(file.width), height: Int(file.height), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        draw(in: context)
        return try #require(context.makeImage())
    }

    func jpeg() throws -> Data { try Self.jpeg(try image()) }

    /// One of the Archive's small pictures.
    /// - Parameter keepsShape: with dark grey around it. Otherwise it is squeezed or stretched.
    func small(_ size: CGSize = CGSize(width: 160, height: 110), keepsShape: Bool = false) throws -> Data {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let area = CGRect(origin: .zero, size: size)
        context.setFillColor(Self.grey(16))
        context.fill(area)
        context.interpolationQuality = .high
        context.draw(try image(), in: keepsShape ? AVMakeRect(aspectRatio: file, insideRect: area).integral : area)
        return try Self.jpeg(try #require(context.makeImage()))
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        return data as Data
    }

    @MainActor private static var films: [String: Task<URL, Error>] = [:]

    /// A film of it, with a keyframe each second. Made once for all tests.
    @MainActor func film() async throws -> URL {
        let name = String(describing: self)
        let film = Self.films[name] ?? Task.detached { try await makeFilm(seconds: 20) }
        Self.films[name] = film
        return try await film.value
    }

    private func makeFilm(seconds: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bars-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(file.width), AVVideoHeightKey: Int(file.height),
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10, AVVideoAverageBitRateKey: 600_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(file.width), kCVPixelBufferHeightKey as String: Int(file.height),
        ])
        writer.add(input)
        // Without sound the player often does not say what it has loaded
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ])
        writer.add(sound)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<seconds * 10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let context = try #require(CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: Int(file.width), height: Int(file.height), bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            var picture = self
            if let late, frame >= late.from * 10 { picture.marks.append(late.mark) }
            picture.draw(in: context, turn: frame)
            // Like the grain of a film, so that there is something to load
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                let row = CVPixelBufferGetBytesPerRow(pixels)
                for line in Int(self.picture.minY)..<Int(self.picture.maxY) {
                    for at in stride(from: Int(self.picture.minX) * 4, to: Int(self.picture.maxX) * 4, by: 9) {
                        base.storeBytes(of: UInt8.random(in: 120...255), toByteOffset: line * row + at, as: UInt8.self)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
            while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            sound.append(try QueueTestClips.silence(from: frame * 2205))
        }
        input.markAsFinished()
        sound.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }
}
