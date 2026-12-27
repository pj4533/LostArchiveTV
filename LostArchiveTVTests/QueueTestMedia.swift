//
//  QueueTestMedia.swift
//  LostArchiveTVTests
//
//  Real video files, and a real web server on this device that can also behave badly.
//

import AVFoundation
import Foundation
import Network
import Testing
@testable import LATV

/// Small video files, written once per test run.
actor QueueTestClips {
    static let shared = QueueTestClips()
    private var clips: [String: Task<URL, Error>] = [:]

    /// A small file of a kind that gave trouble, see docs/clip_types.md.
    static func file(_ name: String) throws -> URL {
        try #require(Bundle(for: TestVideoServer.self).url(forResource: name, withExtension: "mp4"), "\(name).mp4")
    }

    /// - Parameter hasSound: many archive films have no sound track, and AVPlayer treats those differently.
    func clip(seconds: Double, hasSound: Bool = true) async throws -> URL {
        let key = "\(seconds) \(hasSound)"
        if let clip = clips[key] { return try await clip.value }
        let task = Task { try await Self.write(seconds: seconds, hasSound: hasSound) }
        clips[key] = task
        return try await task.value
    }

    /// Opens and runs like any other video, but nothing can decode its picture. Archive.org has such files, for
    /// example HEVC marked as `hev1`.
    func clipWithUnknownPicture(seconds: Double) async throws -> URL {
        var file = try Data(contentsOf: try await clip(seconds: seconds))
        while let name = file.range(of: Data("avc1".utf8), options: .backwards) { file.replaceSubrange(name, with: Data("zzz1".utf8)) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("unknown-\(UUID().uuidString).mp4")
        try file.write(to: url)
        return url
    }

    func soundOnly(seconds: Double) async throws -> URL { try await Self.write(seconds: seconds, hasSound: true, hasPicture: false) }

    private static func write(seconds: Double, hasSound: Bool, hasPicture: Bool = true) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(seconds)-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10, AVVideoAverageBitRateKey: 400_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 120,
        ])
        if hasPicture { writer.add(input) }
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ])
        if hasSound { writer.add(sound) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int(seconds * 10) {
            if !hasPicture {
                while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                sound.append(try silence(from: frame * 2205))
                continue
            }
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(frame * 7 % 255), CVPixelBufferGetBytesPerRow(buffer) * 120)
                // Noise makes the file big enough for a server to stop in the middle of it
                for index in stride(from: 0, to: CVPixelBufferGetBytesPerRow(buffer) * 120, by: 9) {
                    base.storeBytes(of: UInt8.random(in: 0...255), toByteOffset: index, as: UInt8.self)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
            if hasSound {
                while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                sound.append(try silence(from: frame * 2205))
            }
        }
        if hasPicture { input.markAsFinished() }
        if hasSound { sound.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A tenth of a second of sound.
    private static func silence(from sample: Int) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: 22050, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4410, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: 4410,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, let format else { throw CocoaError(.fileWriteUnknown) }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: 4410)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 2205,
            presentationTimeStamp: CMTime(value: Int64(sample), timescale: 22050), packetDescriptions: nil, sampleBufferOut: &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        return buffer
    }
}

/// Serves files over HTTP with byte ranges. The first path component picks the behaviour, so one server covers
/// every case: `/ok/x.mp4`, `/status-503/x.mp4`, `/silent/x.mp4`, `/slow-2/x.mp4`, `/stop-20000/x.mp4`, `/noise/x.mp4`. `/cut-20000/x.mp4` stops only while `isCutOff` is true.
/// `/paced-300000/x.mp4` sends that many bytes a second, and `/begins-10000-23000/x.mp4` does so for the first 23000 bytes of
/// the file only. While `isCutOff` is true, `/page/x.mp4` sends a web page, `/refused/x.mp4` answers 403 and `/lost/x.mp4` 404. `/flaky-70000/x.mp4` is paced, and while `isCutOff` is true it hangs up and answers 503.
/// `/leads/ok/x.mp4` redirects to `/ok/x.mp4` on the host "localhost", which is this server too.
final class TestVideoServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "TestVideoServer")
    private let file: Data
    private var requestLog: [String] = []
    private var connections: [NWConnection] = []
    private var cutOff = false
    private var sent: [String: Int] = [:]

    /// Like a lost network: data stops, and a request made meanwhile is never answered, not even later.
    var isCutOff: Bool {
        get { queue.sync { cutOff } }
        set { queue.sync { cutOff = newValue } }
    }

    static func start(serving url: URL) async throws -> TestVideoServer {
        let server = try TestVideoServer(file: Data(contentsOf: url))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    server.listener.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error):
                    server.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    private init(file: Data) throws {
        self.file = file
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    }

    deinit { stop() }

    func stop() {
        listener.cancel()
        queue.async { [connections] in connections.forEach { $0.cancel() } }
    }

    func url(_ behaviour: String, _ name: String = "clip.mp4") throws -> URL {
        guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(behaviour)/\(name)") else {
            throw URLError(.badURL)
        }
        return url
    }

    /// Behaviours in the order they were first asked for.
    var behavioursSeen: [String] {
        queue.sync {
            requestLog.reduce(into: []) { seen, path in
                let behaviour = path.split(separator: "/").first.map(String.init) ?? ""
                if !seen.contains(behaviour) { seen.append(behaviour) }
            }
        }
    }

    /// The files that were asked for.
    var requestLogNames: Set<String> { queue.sync { Set(requestLog.map { ($0 as NSString).lastPathComponent }) } }

    func requestCount(_ behaviour: String) -> Int {
        queue.sync { requestLog.filter { $0.hasPrefix("/\(behaviour)/") }.count }
    }

    /// Bytes of a paced file that went out so far.
    func sentBytes(path: String) -> Int { queue.sync { sent[path] ?? 0 } }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = received + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                return isComplete ? connection.cancel() : self.receive(connection, all)
            }
            self.answer(String(decoding: all[..<end.lowerBound], as: UTF8.self), connection)
        }
    }

    private func answer(_ request: String, _ connection: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        requestLog.append(path)
        let parts = (path.split(separator: "/").first.map(String.init) ?? "").split(separator: "-").map(String.init)
        let number = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
        switch parts.first {
        case "silent":
            break
        case "status":
            send("HTTP/1.1 \(Int(number)) Status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data(), connection)
        case "slow":
            queue.asyncAfter(deadline: .now() + number) {
                if !self.cutOff { self.sendFile(lines, self.file, connection) }
            }
        case "paced":
            sendFile(lines, file, connection, pace: Pace(path: path, bytes: Int(number)))
        case "flaky":
            guard !cutOff else {
                return send("HTTP/1.1 503 Status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data(), connection)
            }
            sendFile(lines, file, connection, pace: Pace(path: path, bytes: Int(number), isFlaky: true))
        case "begins":
            sendFile(lines, file, connection, pace: Pace(path: path, bytes: Int(number), until: parts.count > 2 ? Int(parts[2]) ?? 0 : 0))
        case "page" where cutOff:
            let page = Data("<html><body>The Internet Archive is temporarily offline</body></html>".utf8)
            send("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.count)\r\nConnection: close\r\n\r\n", page, connection)
        case "refused" where cutOff, "lost" where cutOff:
            send("HTTP/1.1 \(parts.first == "lost" ? 404 : 403) Status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data(), connection)
        case "leads":
            // To the same server under another name, as the permanent address of the Archive leads to one that has the file
            let place = "http://localhost:\(listener.port?.rawValue ?? 0)" + path.dropFirst("/leads".count)
            send("HTTP/1.1 302 Found\r\nLocation: \(place)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data(), connection)
        case "stop":
            sendFile(lines, file, connection, limit: Int(number))
        case "cut":
            sendFile(lines, file, connection, limit: cutOff ? Int(number) : nil)
        case "noise":
            sendFile(lines, Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }), connection)
        default:
            sendFile(lines, file, connection)
        }
    }

    /// - Parameter limit: no byte of the file after this one is ever sent, and the connection stays open.
    private func sendFile(_ lines: [String], _ content: Data, _ connection: NWConnection, limit: Int? = nil,
                          pace: Pace? = nil) {
        var first = 0, last = content.count - 1
        var isPartial = false
        if let header = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
            let bounds = header.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            isPartial = true
            first = bounds.first.flatMap { Int($0) } ?? 0
            if bounds.count > 1, let end = Int(bounds[1]) { last = min(end, last) }
        }
        guard first <= last else {
            return send("HTTP/1.1 416 Range\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data(), connection)
        }
        var head = "HTTP/1.1 \(isPartial ? "206 Partial Content" : "200 OK")\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
        head += "Content-Length: \(last - first + 1)\r\n"
        if isPartial { head += "Content-Range: bytes \(first)-\(last)/\(content.count)\r\n" }
        if let pace {
            send(head + "Connection: close\r\n\r\n", Data(), connection, closes: false)
            return trickle(content, first..<(last + 1), pace, connection)
        }
        let sent = limit.map { max(0, min(last + 1, $0) - first) } ?? (last - first + 1)
        send(head + "Connection: close\r\n\r\n", content.subdata(in: first..<(first + sent)), connection, closes: limit == nil)
    }

    private struct Pace {
        let path: String
        /// Per second.
        let bytes: Int
        /// The place in the file from which everything comes at once.
        var until = Int.max
        var isFlaky = false
    }

    private func trickle(_ file: Data, _ range: Range<Int>, _ pace: Pace, _ connection: NWConnection) {
        if pace.isFlaky, cutOff { return connection.cancel() }
        let size = range.lowerBound >= pace.until ? range.count : max(1, pace.bytes / 20)
        let part = range.prefix(size), after = range.dropFirst(size)
        connection.send(content: file.subdata(in: part), isComplete: after.isEmpty, completion: .contentProcessed { error in
            guard error == nil else { return }
            self.sent[pace.path, default: 0] += part.count
            guard !after.isEmpty else { return }
            self.queue.asyncAfter(deadline: .now() + 0.05) { self.trickle(file, after, pace, connection) }
        })
    }

    private func send(_ head: String, _ body: Data, _ connection: NWConnection, closes: Bool = true) {
        connection.send(content: Data(head.utf8) + body, isComplete: closes, completion: .contentProcessed { _ in })
    }
}
