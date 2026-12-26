//
//  ConverterTurn.swift
//  LostArchiveTV
//

import Foundation
import os
import UIKit

/// Lets one film at a time have its pictures converted. A phone has the memory and the speed for one, not for three.
///
/// A turn lasts for one piece. The film on screen gets it before all others and does not even wait for the end of a piece
/// that another one began. Among equals it is first come, first served, and one that takes long, most often because its
/// bytes are late, lets the others go first after a while. What was begun and not finished is done again later.
///
/// While the app is not on screen the system takes encoders away, so nobody gets a turn then.
actor ConverterTurn {
    static let shared = ConverterTurn()

    /// One film that wants turns.
    final class Film: Sendable {
        private let rank: OSAllocatedUnfairLock<StorePriority>
        /// Lets go of the memory for converting, once another film has the turn.
        let rest: @Sendable () async -> Void

        init(priority: StorePriority = .current, rest: @escaping @Sendable () async -> Void) {
            rank = OSAllocatedUnfairLock(initialState: priority)
            self.rest = rest
        }

        fileprivate(set) var priority: StorePriority {
            get { rank.withLock { $0 } }
            set { rank.withLock { $0 = newValue } }
        }
    }

    private struct Waiting {
        let ticket: Int
        let film: Film
        let begin: CheckedContinuation<Void, Error>
    }
    private struct Running {
        let ticket: Int
        let film: Film
        let since: ContinuousClock.Instant
        var stop: (@Sendable () -> Void)?
        var isStopped = false
    }

    private var waiting: [Waiting] = []
    private var running: Running?
    private var tickets = 0
    /// The film whose decoder and encoder are still there.
    private weak var last: Film?
    /// How long a film may keep others of its rank waiting. Doubles whenever it was not enough, or a piece that needs more
    /// would never be finished.
    private var patience: [ObjectIdentifier: Duration] = [:]
    private let patienceAtFirst: Duration
    private var check: Task<Void, Never>?
    private var isSuspended = false
    private let appState: AppState
    private var listener: Task<Void, Never>?

    /// - Parameter center: where the app says that it leaves the screen.
    init(patience: Duration = .seconds(4), center: NotificationCenter = .default) {
        patienceAtFirst = patience
        appState = AppState(center)
        Task { await listen() }
    }

    deinit {
        listener?.cancel()
        check?.cancel()
    }

    /// One after the other: when the app comes back at once, "back" must not be heard before "away".
    private func listen() {
        listener = Task { [weak self, changes = appState.changes] in
            for await isAway in changes {
                if isAway { await self?.suspend() } else { await self?.resume() }
            }
        }
    }

    /// Notes from the beginning on whether the app leaves the screen.
    private final class AppState: @unchecked Sendable {       // nothing in it changes
        let changes: AsyncStream<Bool>
        private let center: NotificationCenter
        private let observers: [any NSObjectProtocol]

        init(_ center: NotificationCenter) {
            let (changes, note) = AsyncStream.makeStream(of: Bool.self)
            self.changes = changes
            self.center = center
            observers = [
                center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in note.yield(true) },
                center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in note.yield(false) },
            ]
        }

        deinit { observers.forEach(center.removeObserver) }
    }

    // MARK: - Turns

    /// Does the work when it is the film's turn. It is cancelled and done again when another film needs the turn more.
    func run<Value: Sendable>(_ film: Film, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        while true {
            try await waitForTurn(of: film)
            // It is this film's turn now, whatever happens
            if let last, last !== film { await last.rest() }
            last = film
            let task = Task { try await work() }
            running?.stop = { task.cancel() }
            if running?.isStopped == true { task.cancel() }
            let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
            let wasStopped = running?.isStopped == true
            running = nil
            if isSuspended { await letGo(of: film) }
            next()
            if wasStopped, !Task.isCancelled, case .failure = result { continue }
            if case .success = result { patience[ObjectIdentifier(film)] = nil }
            return try result.get()
        }
    }

    private func waitForTurn(of film: Film) async throws {
        tickets += 1
        let ticket = tickets
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (begin: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    begin.resume(throwing: CancellationError())
                } else {
                    waiting.append(Waiting(ticket: ticket, film: film, begin: begin))
                    next()
                }
            }
        } onCancel: {
            Task { await self.giveUp(ticket) }
        }
    }

    /// The film came on screen, or left it.
    func setPriority(_ priority: StorePriority, of film: Film) {
        film.priority = priority
        next()
    }

    /// The film is gone.
    func forget(_ film: Film) {
        patience[ObjectIdentifier(film)] = nil
        if last === film { last = nil }
    }

    private func giveUp(_ ticket: Int) {
        guard let index = waiting.firstIndex(where: { $0.ticket == ticket }) else { return }
        waiting.remove(at: index).begin.resume(throwing: CancellationError())
    }

    /// Gives the turn away if it is free, or takes it back from a film that matters less.
    private func next() {
        guard !isSuspended, let index = waiting.indices.max(by: { isLess(waiting[$0], waiting[$1]) }) else { return }
        guard let running else {
            let chosen = waiting.remove(at: index)
            self.running = Running(ticket: chosen.ticket, film: chosen.film, since: .now)
            chosen.begin.resume()
            if !waiting.isEmpty { next() }
            return
        }
        guard !running.isStopped else { return }
        let rival = waiting[index].film
        if running.film.priority < rival.priority { return stop() }
        guard running.film.priority == rival.priority, running.film !== rival else { return }
        let id = ObjectIdentifier(running.film), limit = patience[id] ?? patienceAtFirst
        let left = limit - (.now - running.since)
        if left <= .zero {
            patience[id] = min(limit * 2, .seconds(64))
            stop()
        } else {
            check?.cancel()
            check = Task { [weak self] in
                do { try await Task.sleep(for: left) } catch { return }
                await self?.next()
            }
        }
    }

    private func isLess(_ one: Waiting, _ other: Waiting) -> Bool {
        one.film.priority == other.film.priority ? one.ticket > other.ticket : one.film.priority < other.film.priority
    }

    private func stop() {
        running?.isStopped = true
        running?.stop?()
    }

    // MARK: - Leaving the screen

    private func suspend() async {
        isSuspended = true
        if running != nil { return stop() }     // it lets go of its memory when it ends
        if let last { await letGo(of: last) }
    }

    /// The app can come back before the film has let go. Then another film may have its turn by now, and that one must not be
    /// forgotten: it would keep its decoder and encoder beside the next one.
    private func letGo(of film: Film) async {
        await film.rest()
        if last === film, running == nil { last = nil }
    }

    private func resume() {
        isSuspended = false
        next()
    }
}
