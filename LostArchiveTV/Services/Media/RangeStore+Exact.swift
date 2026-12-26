//
//  RangeStore+Exact.swift
//  LostArchiveTV
//

import Foundation

/// Small parts of a film, asked for exactly. The index of a long film is read in pieces of a few kB that lie megabytes apart. In
/// blocks of 256 kB that would load most of it, which is what reading it in pieces is there to avoid.
extension RangeStore {
    /// More than this is better read in blocks, which are kept.
    static let longestExact: Int64 = 128 * 1024

    /// The bytes of a range, exactly. They are not kept: the caller has to.
    ///
    /// There is only one quick attempt here. Whatever goes wrong, `bytes(_:of:priority:)` deals with it and waits as long as it takes.
    func exactBytes(_ range: Range<Int64>, of file: StoreFile, priority: StorePriority) async throws -> Data {
        // Opens the film. Its size is needed to know that an answer belongs to it
        let size = try await size(of: file, priority: priority)
        guard range.lowerBound >= 0, range.upperBound <= size else { throw RangeStoreError.outside(size: size) }
        guard !range.isEmpty else { return Data() }
        if range.count <= Self.longestExact, !isSuspended, !isHere(range, of: file),
           let data = await quickly(range, of: file, size: size, priority: priority) {
            return data
        }
        try Task.checkCancellation()
        return try await bytes(range, of: file, priority: priority)
    }

    private func isHere(_ range: Range<Int64>, of file: StoreFile) -> Bool {
        guard let film = films[file.key] else { return false }
        let blocks = Int(range.lowerBound / Self.blockBytes)...Int((range.upperBound - 1) / Self.blockBytes)
        return blocks.allSatisfy { memory.contains($0, of: film.key) || film.onDisk.contains($0) }
    }

    private func quickly(_ range: Range<Int64>, of file: StoreFile, size: Int64, priority: StorePriority) async -> Data? {
        let time = ProcessInfo.processInfo.systemUptime
        let mirror = file.mirrors.first { troubled[Self.server(redirects[$0] ?? $0)] ?? 0 < time }
        guard let mirror else { return nil }
        for _ in 0..<5 {
            let url = redirects[mirror] ?? mirror, host = Self.server(url)
            do { try await throttle.enter(UUID(), host: host, priority: priority) } catch { return nil }
            guard !isSuspended else {
                await throttle.leave(host: host)
                return nil
            }
            let reply = await ask(url, host: host, range, of: file, size: size)
            await throttle.leave(host: host)
            switch reply {
            case .data(let data): return data
            case .moved(let target): redirects[mirror] = target
            case .useless: return nil
            }
        }
        return nil
    }

    private enum Reply {
        case data(Data)
        case moved(URL)
        case useless
    }

    private func ask(_ url: URL, host: String, _ range: Range<Int64>, of file: StoreFile, size: Int64) async -> Reply {
        let began = ProcessInfo.processInfo.systemUptime
        let transfer = RangeTransfer(RangeTransfer.request(url, bytes: range, cookie: cookie(), silence: configuration.silence), in: session)
        return await withTaskCancellationHandler {
            defer { transfer.cancel() }
            var data = Data(capacity: range.count)
            do {
                for try await event in transfer.events {
                    switch event {
                    case .answer(let response):
                        await throttle.note(status: response.statusCode, host: host, item: file.identifier,
                                            retryAfter: RangeAnswer.retryAfter(response), began: began)
                        if (301...308).contains(response.statusCode), let place = response.value(forHTTPHeaderField: "Location"),
                           let target = URL(string: place, relativeTo: url)?.absoluteURL { return .moved(target) }
                        let answer = RangeAnswer(response)
                        // Never the whole film instead of a few kB of it
                        guard response.statusCode == 206, answer.start == range.lowerBound, answer.total ?? size == size else { return .useless }
                    case .data(let part):
                        data.append(part)
                        films[file.key]?.network += Int64(part.count)
                        films[file.key]?.lastByteAt = ProcessInfo.processInfo.systemUptime
                        guard data.count <= range.count else { return .useless }
                    }
                }
            } catch {
                return .useless
            }
            return data.count == range.count ? .data(data) : .useless
        } onCancel: { transfer.cancel() }
    }

    private static func server(_ url: URL) -> String { "\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")" }
}
