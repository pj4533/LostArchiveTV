//
//  RangeStore+Loading.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// What a server says to a request for the first byte of a file.
struct StatusAnswer: Equatable, Sendable {
    let status: Int
    let host: String
    var isServed: Bool { (200..<300).contains(status) }
}

extension RangeStore {
    /// One run of blocks on its way, over as many requests as it takes. Only used on the actor.
    final class Load {
        let id = UUID()
        /// The block that is loading now.
        var block: Int
        /// The block behind the last one.
        var end: Int
        /// What has arrived of `block`.
        var partial = Data()
        var priority: StorePriority
        var task: Task<Void, Never>?
        var transfer: RangeTransfer?
        /// A wait before the next try, to be cut short when there is hope.
        var pause: Task<Void, Never>?
        /// The transfer was ended by the app, not by the server.
        var isInterrupted = false
        var isStopped = false

        /// Since the last real progress.
        var failures = 0
        var tries: [URL: Int] = [:]
        var refused: [URL: (status: Int, at: Double)] = [:]
        /// Addresses with a file of another size.
        var others: [URL: Int64] = [:]
        /// Addresses that were left because they sent too little. Each is left only once, so two slow ones do not take turns.
        var slow: Set<URL> = []

        init(_ blocks: Range<Int>, priority: StorePriority) {
            block = blocks.lowerBound
            end = blocks.upperBound
            self.priority = priority
        }

        var blocks: Range<Int> { block..<max(block, end) }
        var position: Int64 { Int64(block) * RangeStore.blockBytes + Int64(partial.count) }
    }

    private enum Outcome {
        case done
        case interrupted
        /// Connection lost, silence, a server in trouble or a useless answer.
        case failed(hadProgress: Bool)
        case refused(Int)
        case moved(URL)
        case otherSize(Int64)
        /// It sends, but far less than usual, and there is another address.
        case slow
    }

    /// Less than this between two failures is no progress, or a server that sends a few bytes and hangs up is asked for ever.
    private static let progress: Int64 = 65_536
    private static let mostRedirects = 5

    // MARK: - Starting and stopping

    func begin(_ blocks: Range<Int>, of film: Film, priority: StorePriority) {
        let load = Load(blocks, priority: priority)
        film.loads.append(load)
        load.task = Task { await run(load, film) }
    }

    func raise(_ load: Load, to priority: StorePriority) {
        guard load.priority < priority else { return }
        load.priority = priority
        let id = load.id
        Task { await throttle.raise(id, to: priority) }
    }

    /// Ends it for good. Whoever still needs its blocks starts another one.
    func stop(_ load: Load, of film: Film) {
        load.isStopped = true
        load.task?.cancel()
        load.transfer?.cancel()
        load.pause?.cancel()
        film.loads.removeAll { $0 === load }
    }

    /// Ends all requests, and every wait. The loads go on where they were, now or after `resume()`.
    func interruptLoads() {
        for load in films.values.flatMap(\.loads) {
            load.isInterrupted = load.transfer != nil
            load.transfer?.cancel()
        }
        exact.values.forEach { $0.cancel() }
        exact = [:]
        hurry()
    }

    /// Tries again at once whatever waits after a failure.
    func hurry() {
        for load in films.values.flatMap(\.loads) {
            load.failures = 0
            load.pause?.cancel()
        }
    }

    // MARK: - Loading

    private func run(_ load: Load, _ film: Film) async {
        var failure: Error?
        while load.block < load.end, !load.isStopped {
            await waitWhileSuspended()
            guard !load.isStopped else { break }
            guard let mirror = await mirror(for: load, film) else {
                failure = RangeStoreError.refused(load.refused.mapValues(\.status))
                break
            }
            let outcome = await ask(mirror, load, film)
            guard !load.isStopped else { break }
            switch outcome {
            case .done, .interrupted, .moved: break
            case .refused(let status):
                load.refused[mirror] = (status, now)
                redirects[mirror] = nil
            case .otherSize(let size):
                load.others[mirror] = size
                if let size = agreedSize(load, film) {
                    if let old = film.size { film.denied.insert(old) }
                    film.denied.remove(size)
                    await replace(film, size: size)
                }
            case .failed(let hadProgress): await waitAfterFailure(of: mirror, load, film, hadProgress: hadProgress)
            case .slow:
                // Nothing has failed and nothing is lost: the next address goes on where this one was
                load.slow.insert(mirror)
                slow[Self.host(address(mirror))] = now + configuration.slowFor
                Logger.network.info("A server sends too little, asking another one")
            }
        }
        film.loads.removeAll { $0 === load }
        // Not the ones that only wanted these blocks ahead: they would ask for them again at once
        for reader in film.readers.values where load.blocks.contains(reader.block) { reader.wake(failure) }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func waitWhileSuspended() async {
        while isSuspended { await withCheckedContinuation { sleepers.append($0) } }
    }

    private func waitAfterFailure(of mirror: URL, _ load: Load, _ film: Film, hadProgress: Bool) async {
        load.failures += 1
        // A connection that broke in the middle can happen to any server
        if !hadProgress {
            load.tries[mirror, default: 0] += 1
            noteTrouble(host: Self.host(address(mirror)))
        }
        // The permanent address may name a better server the next time
        redirects[mirror] = nil
        let round = (load.failures - 1) / max(1, film.file.mirrors.count - load.refused.count)
        let delay = configuration.delays[min(round, configuration.delays.count - 1)]
        guard delay > 0, !isSuspended else { return }
        let pause = Task<Void, Never> { try? await Task.sleep(for: .seconds(delay)) }
        load.pause = pause
        await pause.value
        load.pause = nil
    }

    /// The size on the servers, once no address is left that could still have the expected file.
    private func agreedSize(_ load: Load, _ film: Film) -> Int64? {
        let open = film.file.mirrors.filter { load.refused[$0] == nil && load.others[$0] == nil && load.tries[$0] ?? 0 < 2 }
        guard open.isEmpty else { return nil }
        return film.file.mirrors.lazy.compactMap { load.others[$0] }.first
    }

    // MARK: - Choosing an address

    /// The first address that has no trouble and a free connection. Nil when all have refused the file.
    private func mirror(for load: Load, _ film: Film) async -> URL? {
        let mirrors = film.file.mirrors
        if load.refused.count < mirrors.count {
            load.refused = load.refused.filter { now - $0.value.at < configuration.refusal }
        }
        return await best(of: mirrors.filter { load.refused[$0] == nil }, priority: load.priority, others: load.others,
                          tries: load.tries, left: load.slow)?.mirror
    }

    /// - Returns: `isReady` is false when even the best address is in trouble or has to be left alone for now.
    /// - Parameter left: addresses that the caller has left because they sent too little.
    func best(of mirrors: [URL], priority: StorePriority, others: [URL: Int64] = [:],
              tries: [URL: Int] = [:], left: Set<URL> = []) async -> (mirror: URL, isReady: Bool)? {
        var best: (mirror: URL, isReady: Bool, key: [Double])?
        for (index, mirror) in mirrors.enumerated() {
            let host = Self.host(address(mirror))
            let outlook = await throttle.outlook(host: host, priority: priority)
            let isReady = troubled[host] ?? 0 <= now && outlook.pause <= 0
            // A slow server still brings the film, so it comes before one that is in trouble
            let isSlow = left.contains(mirror) || slow[host] ?? 0 > now
            let key = [others[mirror] == nil ? 0 : 1, isReady ? 0 : 1, outlook.pause, isSlow ? 1 : 0, Double(tries[mirror] ?? 0),
                       outlook.isFull ? 1 : 0, Double(index)]
            if best.map({ key.lexicographicallyPrecedes($0.key) }) ?? true { best = (mirror, isReady, key) }
        }
        return best.map { ($0.mirror, $0.isReady) }
    }

    func noteTrouble(host: String) { troubled[host] = now + configuration.trouble }

    func address(_ mirror: URL) -> URL { redirects[mirror] ?? mirror }

    static func host(_ url: URL) -> String { "\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")" }

    // MARK: - One request

    /// Asks one address, following redirects one request at a time, so that each host sees only as many as it may.
    private func ask(_ mirror: URL, _ load: Load, _ film: Film) async -> Outcome {
        for _ in 0...Self.mostRedirects {
            let url = address(mirror), host = Self.host(url)
            do { try await throttle.enter(load.id, host: host, priority: load.priority) } catch { return .interrupted }
            guard !load.isStopped, !isSuspended else {
                await throttle.leave(host: host)
                return .interrupted
            }
            let outcome = await transfer(from: url, mirror, load, film)
            await throttle.leave(host: host)
            guard case .moved(let target) = outcome else { return outcome }
            if redirects.count > 500 { redirects = [:] }
            redirects[mirror] = target
        }
        return .failed(hadProgress: false)
    }

    private func transfer(from url: URL, _ mirror: URL, _ load: Load, _ film: Film) async -> Outcome {
        let end = min(Int64(load.end) * Self.blockBytes, film.size ?? .max)
        guard load.position < end else { return .done }
        let isAlone = film.file.mirrors.count - load.refused.count < 2
        let silence = min(configuration.longestSilence,
                          (isAlone ? configuration.silenceAlone : configuration.silence) * pow(2, Double(load.tries[mirror] ?? 0)))
        let transfer = RangeTransfer(
            RangeTransfer.request(url, bytes: load.position..<end, cookie: cookie(), silence: silence), in: session)
        load.transfer = transfer
        load.isInterrupted = false
        defer {
            transfer.cancel()
            load.transfer = nil
        }
        let began = now, first = load.position
        do {
            for try await event in transfer.events {
                guard !load.isStopped else { return .interrupted }
                switch event {
                case .answer(let response):
                    film.lastStatus[mirror] = response.statusCode
                    if let bad = await judge(response, from: url, mirror, load, film, began: began) { return bad }
                case .data(let data):
                    await take(data, load, film)
                    if load.position - first >= Self.progress {
                        load.failures = 0
                        load.tries[mirror] = nil
                        troubled[Self.host(url)] = nil
                    }
                    if load.isStopped { return .interrupted }
                    if load.block >= load.end {
                        noteSpeed(load.position - first, since: began)
                        return .done
                    }
                    if isLate(mirror, load, film, received: load.position - first, since: began) { return .slow }
                }
            }
        } catch {
            guard !load.isInterrupted else { return .interrupted }
            // The code only: the text can contain the address
            Logger.network.info("A range ended early (\((error as NSError).code)), \(load.position - first) bytes came")
            // A server that fell silent is left, however much it sent before. One that hung up is asked for the rest
            let isSilent = (error as? URLError)?.code == .timedOut
            return .failed(hadProgress: !isSilent && load.position - first >= Self.progress)
        }
        guard !load.isInterrupted, !load.isStopped else { return .interrupted }
        if film.size == nil, load.position > first {
            // A server that never states the size has sent all there is
            film.size = load.position
            await completeBlock(load, film)
            film.readers.values.forEach { $0.wake() }
            load.end = load.block
            return .done
        }
        return load.block >= load.end ? .done : .failed(hadProgress: load.position - first >= Self.progress)
    }

    /// Only requests that brought enough to say something: the answer to a small one is mostly waiting.
    private func noteSpeed(_ received: Int64, since began: Double) {
        guard received >= Self.progress, now > began else { return }
        usual.note(speed: Double(received) / (now - began))
    }

    /// Whether this request brings so much less than requests usually do that another address should go on with it. Measured against
    /// the other requests and not against a number, because on a slow line every server is slow, and changing would help nobody.
    private func isLate(_ mirror: URL, _ load: Load, _ film: Film, received: Int64, since began: Double) -> Bool {
        let elapsed = now - began
        // Somebody looks at a black picture meanwhile
        let patience = load.priority == .current ? configuration.lateAfter / 2 : configuration.lateAfter
        let speed = usual.knowsSpeed ? usual.speed : configuration.expectedSpeed
        guard elapsed >= patience, !load.slow.contains(mirror), Double(received) / elapsed * configuration.lateShare < speed else { return false }
        return film.file.mirrors.contains {
            $0 != mirror && load.refused[$0] == nil && load.others[$0] == nil && !load.slow.contains($0)
                && slow[Self.host(address($0))] ?? 0 <= now && troubled[Self.host(address($0))] ?? 0 <= now
        }
    }

    /// - Returns: nil when the bytes that follow are the ones that were asked for.
    private func judge(_ response: HTTPURLResponse, from url: URL, _ mirror: URL, _ load: Load, _ film: Film,
                       began: Double) async -> Outcome? {
        let status = response.statusCode
        await throttle.note(status: status, host: Self.host(url), item: film.file.identifier,
                            retryAfter: RangeAnswer.retryAfter(response), began: began)
        let answer = RangeAnswer(response)
        switch status {
        case 301, 302, 303, 307, 308:
            guard let place = response.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: place, relativeTo: url)?.absoluteURL else { return .failed(hadProgress: false) }
            return .moved(target)
        case 401, 403, 404, 410: return .refused(status)
        case 416: return answer.total.flatMap { $0 == film.size ? nil : .otherSize($0) } ?? .refused(status)
        case 200, 206: break
        default: return .failed(hadProgress: false)
        }
        // Also a server that ignores the range and sends the file from its beginning
        guard answer.start == load.position else { return .failed(hadProgress: false) }
        if let total = answer.total {
            if let size = film.size, size != total { return .otherSize(total) }
            film.size = total
        }
        return nil
    }

    private func take(_ data: Data, _ load: Load, _ film: Film) async {
        film.network += Int64(data.count)
        film.lastByteAt = now
        var rest = data[...]
        while !rest.isEmpty, load.block < load.end, !load.isStopped {
            let part = rest.prefix(Int(film.length(of: load.block)) - load.partial.count)
            load.partial.append(part)
            rest = rest.dropFirst(part.count)
            if load.partial.count == film.length(of: load.block) {
                await completeBlock(load, film)
            } else if part.isEmpty {
                return // More than the file holds
            }
        }
        // Blocks that are still loading count too, and with several readers they are many
        memory.shrink(unfinishedBytes)
        for reader in film.readers.values where reader.block == load.block {
            let needed = min(reader.range.upperBound, film.size ?? .max, Int64(load.block + 1) * Self.blockBytes)
            if load.position >= needed { reader.wake() }
        }
    }

    private func completeBlock(_ load: Load, _ film: Film) async {
        guard !load.partial.isEmpty else { return }
        let block = load.block, data = load.partial, generation = film.generation
        load.partial = Data()
        load.block += 1
        memory.insert(data, block, of: film.key, beside: unfinishedBytes)
        for reader in film.readers.values where reader.block == block { reader.wake() }
        guard let disk, let size = film.size else { return }
        // Waiting for the disk also keeps the network from being faster than it
        let isKept = await disk.write(data, "\(block)", of: film.key, size: size, version: film.file.version)
        if isKept, film.generation == generation { film.onDisk.insert(block) }
    }

    // MARK: - Status

    /// The status that a server answers to a request for the first byte, or nil without an answer in time. Always asks the
    /// server, and never keeps anything. For the question whether a film is gone.
    func status(of url: URL, item: String? = nil, within seconds: Double = 20) async -> Int? {
        await answer(of: url, item: item, within: seconds)?.status
    }

    /// The same with the server that said it, at the end of all redirects.
    func answer(of url: URL, item: String? = nil, within seconds: Double = 20) async -> StatusAnswer? {
        await withTaskGroup(of: StatusAnswer?.self) { group in
            group.addTask { await self.askStatus(url, item: item ?? Self.item(of: url), silence: seconds) }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private func askStatus(_ url: URL, item: String, silence: Double) async -> StatusAnswer? {
        var url = url
        for _ in 0...Self.mostRedirects {
            let host = Self.host(url)
            do { try await throttle.enter(UUID(), host: host, priority: .stock) } catch { return nil }
            let began = now
            let transfer = RangeTransfer(RangeTransfer.request(url, bytes: 0..<1, cookie: cookie(), silence: silence), in: session)
            let response = await withTaskCancellationHandler {
                defer { transfer.cancel() }
                return try? await transfer.events.first { _ in true }
            } onCancel: { transfer.cancel() }
            await throttle.leave(host: host)
            guard case .answer(let answer)? = response else { return nil }
            await throttle.note(status: answer.statusCode, host: host, item: item,
                                retryAfter: RangeAnswer.retryAfter(answer), began: began)
            guard (301...308).contains(answer.statusCode), let place = answer.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: place, relativeTo: url)?.absoluteURL else { return StatusAnswer(status: answer.statusCode, host: host) }
            url = target
        }
        return nil
    }

    /// The item in an address such as `/download/ITEM/film.mp4` or `/12/items/ITEM/film.mp4`.
    static func item(of url: URL) -> String {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(where: { ["download", "items"].contains($0) }), index + 1 < parts.count else {
            return url.deletingLastPathComponent().path
        }
        return parts[index + 1]
    }
}
