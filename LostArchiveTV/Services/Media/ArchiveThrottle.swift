//
//  ArchiveThrottle.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Decides when the next request may go to the Internet Archive, for everything that loads through the store.
///
/// It keeps the number of connections small, waits when a server asks for it, and notices when the Archive refuses this
/// client as a whole. None of that says anything about a video.
actor ArchiveThrottle {
    static let shared = ArchiveThrottle()

    struct Limits: Equatable, Sendable {
        var perHost = 4
        var total = 6

        init(perHost: Int = 4, total: Int = 6) {
            self.perHost = perHost
            self.total = total
        }

        init(_ conditions: NetworkConditions) {
            self = conditions.isConstrained ? Limits(perHost: 1, total: 1)
                : conditions.isExpensive ? Limits(perHost: 2, total: 4) : Limits()
        }
    }

    enum State: String, Sendable {
        case open
        /// A server said that there were too many requests.
        case slowed
        /// Refusals for so many different items that they must be about this client.
        case blocked
    }

    private struct Ticket {
        let id: UUID
        let host: String
        var priority: StorePriority
        let order: Int
        let isPatient: Bool
        let continuation: CheckedContinuation<Void, Error>
    }

    /// A time to wait, which doubles when the same trouble goes on.
    private struct Pause {
        var until = 0.0
        var began = 0.0
        var length = 0.0
    }

    /// With refusals for more items than this in `window` seconds, the client counts as blocked.
    private static let mostRefused = 3
    private static let window = 60.0
    /// How long there are fewer connections after a 429.
    private static let slowFor = 60.0
    /// A server that asks for hours is asked again after this.
    private static let longest = 600.0

    private let now: @Sendable () -> Double
    private var limits: Limits
    private var waiting: [Ticket] = []
    private var orders = 0
    private var open: [String: Int] = [:]
    private var everyHost = Pause()
    private var pauses: [String: Pause] = [:]
    private var slowUntil = 0.0
    private var refusals: [String: Double] = [:]
    private var servedAfterRefusal = true
    private var wasBlocked = false
    private var timer: Task<Void, Never>?

    init(limits: Limits = Limits(), now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.limits = limits
        self.now = now
    }

    func use(_ limits: Limits) {
        self.limits = limits
        admit()
    }

    // MARK: - Connections

    /// The host asked for a pause, and the caller did not want to wait for its end.
    struct Paused: Error {}

    /// Waits until a request to this host may start. Every call that returns needs one `leave`.
    /// - Parameter isPatient: false throws `Paused` instead of waiting for the end of a pause.
    func enter(_ id: UUID, host: String, priority: StorePriority, isPatient: Bool = true) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                orders += 1
                waiting.append(Ticket(id: id, host: host, priority: priority, order: orders, isPatient: isPatient,
                                      continuation: continuation))
                admit()
            }
        } onCancel: {
            Task { await self.giveUp(id) }
        }
    }

    func leave(host: String) {
        open[host, default: 1] -= 1
        if open[host] ?? 0 <= 0 { open[host] = nil }
        admit()
    }

    /// Someone more important waits for the same bytes now.
    func raise(_ id: UUID, to priority: StorePriority) {
        guard let index = waiting.firstIndex(where: { $0.id == id }), waiting[index].priority < priority else { return }
        waiting[index].priority = priority
        admit()
    }

    /// Seconds until the host may be asked again, and whether all its connections are in use.
    func outlook(host: String, priority: StorePriority) -> (pause: Double, isFull: Bool) {
        (max(0, pause(host) - now()), !hasPlace(host, priority))
    }

    private func giveUp(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func admit() {
        for ticket in waiting where !ticket.isPatient && pause(ticket.host) > now() {
            waiting.removeAll { $0.id == ticket.id }
            ticket.continuation.resume(throwing: Paused())
        }
        for ticket in waiting.sorted(by: { ($1.priority, $0.order) < ($0.priority, $1.order) }) {
            guard pause(ticket.host) <= now(), hasPlace(ticket.host, ticket.priority) else { continue }
            open[ticket.host, default: 0] += 1
            waiting.removeAll { $0.id == ticket.id }
            ticket.continuation.resume()
        }
        wakeLater()
    }

    private func pause(_ host: String) -> Double { max(everyHost.until, pauses[host]?.until ?? 0) }

    /// The last connection stays free for the video on screen, which would otherwise wait for a request of the stock.
    private func hasPlace(_ host: String, _ priority: StorePriority) -> Bool {
        let limits = isSlow ? Limits(perHost: 1, total: min(2, self.limits.total)) : self.limits
        func fits(_ used: Int, _ most: Int) -> Bool { used < (priority == .current ? most : max(1, most - 1)) }
        return fits(open.values.reduce(0, +), limits.total) && fits(open[host] ?? 0, limits.perHost)
    }

    /// A pause ends without anything happening, so somebody has to look.
    private func wakeLater() {
        timer?.cancel()
        timer = nil
        let time = now()
        let ends = waiting.map { pause($0.host) }.filter { $0 > time }
        guard let next = ends.min() else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next - time + 0.01))
            guard !Task.isCancelled else { return }
            await self?.admit()
        }
    }

    // MARK: - Answers

    /// - Parameters:
    ///   - began: when the request started, by the same clock. Requests that ran side by side get the same bad answer,
    ///     which must not count as one after another.
    func note(status: Int, host: String, item: String, retryAfter: Double? = nil, began: Double) {
        let time = now()
        switch status {
        case 200..<400:
            // An answer to a request from before the pause says nothing about the time after it
            if let pause = pauses[host], began >= pause.until { pauses[host] = nil }
            if began >= everyHost.until { everyHost.length = 0 }
            if status < 300, refusals[item] == nil { servedAfterRefusal = true }
        case 429:
            Self.extend(&everyHost, retryAfter: retryAfter, first: 1, most: 60, began: began, now: time)
            slowUntil = max(slowUntil, everyHost.until + Self.slowFor)
            Logger.network.warning("The Archive asks for fewer requests, waiting \(self.everyHost.until - time, format: .fixed(precision: 1)) s")
        case 503:
            Self.extend(&pauses[host, default: Pause()], retryAfter: retryAfter, first: 0.5, most: 8, began: began, now: time)
        case 401, 403:
            refusals[item] = time
            servedAfterRefusal = false
            _ = isBlocked
        default: break
        }
        admit()
    }

    private static func extend(_ pause: inout Pause, retryAfter: Double?, first: Double, most: Double, began: Double, now: Double) {
        if began >= pause.began || pause.length == 0 {
            pause.length = min(most, pause.length == 0 ? first : pause.length * 2)
            pause.began = now
        }
        pause.until = max(pause.until, now + min(longest, retryAfter ?? pause.length))
    }

    /// While this is true, a refusal proves nothing about a video.
    var isBlocked: Bool {
        let time = now()
        refusals = refusals.filter { time - $0.value < Self.window }
        let isBlocked = refusals.count > Self.mostRefused
        if isBlocked != wasBlocked {
            wasBlocked = isBlocked
            Logger.network.warning("blocked: \(isBlocked), refused items in the last minute: \(self.refusals.count)")
        }
        return isBlocked
    }

    /// An item that is served shows that the others were refused for their own sake. Then there is no reason to be slow,
    /// although refusals still prove nothing for a while.
    private var isSlow: Bool { slowUntil > now() || (isBlocked && !servedAfterRefusal) }

    var state: State { isBlocked ? .blocked : slowUntil > now() ? .slowed : .open }

    /// The network is another one. What a server said to the old address does not hold for the new one.
    func forgetTrouble() {
        everyHost = Pause()
        pauses = [:]
        slowUntil = 0
        refusals = [:]
        servedAfterRefusal = true
        admit()
    }
}
