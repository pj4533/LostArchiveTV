//
//  PieceLedger.swift
//  LostArchiveTV
//

import Foundation
import os

/// Notes which pieces of a film are complete in this app, and which ones somebody waits for.
///
/// AVPlayer cannot tell: it only sees the server inside the app. That one hands over a finished piece at once, however
/// long the Archive took for its bytes. So whether a film is ready, late or broken is decided with this.
final class PieceLedger: Sendable {
    /// What is there from some moment of the film on.
    struct Stretch: Equatable, Sendable {
        /// Seconds without a gap.
        var seconds = 0.0
        /// Pieces without a gap, with the one that the moment is in.
        var pieces = 0
        /// There is no gap until the end of the film.
        var reachesEnd = false
        /// The first missing piece was asked for, or the film could not be opened yet.
        var isAwaited = false

        /// AVPlayer starts only when it has two fragments.
        static let neededPieces = 2

        /// Whether a film can start from here.
        var isEnough: Bool { reachesEnd || (pieces >= Self.neededPieces && seconds >= SlotReadiness.neededSeconds) }
    }

    private enum Mark { case none, asked, built }

    private struct State {
        var ends: [Double] = []
        var marks: [Mark] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// The film is open now, and its pieces are known. Before that, everything counts as awaited.
    func open(seconds: [Double]) {
        state.withLock { state in
            var end = 0.0
            state.ends = seconds.map { end += $0; return end }
            state.marks = seconds.map { _ in .none }
        }
    }

    /// Somebody needs the piece. Stays true when the player gives up on it, until it is built.
    func ask(_ piece: Int) {
        state.withLock { state in
            guard state.marks.indices.contains(piece), state.marks[piece] == .none else { return }
            state.marks[piece] = .asked
        }
    }

    func built(_ piece: Int) {
        state.withLock { state in
            guard state.marks.indices.contains(piece) else { return }
            state.marks[piece] = .built
        }
    }

    /// A piece that was built is not in memory any more, and somebody needs it.
    func dropped(_ piece: Int) {
        state.withLock { state in
            guard state.marks.indices.contains(piece), state.marks[piece] == .built else { return }
            state.marks[piece] = .none
        }
    }

    /// The piece that holds this moment. Nil before the film is open.
    func piece(at seconds: Double) -> Int? {
        state.withLock { $0.ends.isEmpty ? nil : Self.piece(at: seconds, $0) }
    }

    func stretch(from seconds: Double) -> Stretch {
        state.withLock { state in
            guard !state.ends.isEmpty else { return Stretch(isAwaited: true) }
            let first = Self.piece(at: seconds, state)
            let gap = state.marks[first...].firstIndex { $0 != .built } ?? state.marks.endIndex
            guard gap > first else { return Stretch(isAwaited: state.marks[gap] == .asked) }
            return Stretch(seconds: max(0, state.ends[gap - 1] - max(0, seconds)), pieces: gap - first,
                           reachesEnd: gap == state.marks.endIndex,
                           isAwaited: gap < state.marks.endIndex && state.marks[gap] == .asked)
        }
    }

    private static func piece(at seconds: Double, _ state: State) -> Int {
        state.ends.firstIndex { $0 > seconds } ?? state.ends.endIndex - 1
    }
}

extension SlotReadiness {
    /// The rule for films that are played through `MediaServer`. That the player expects to keep up means nothing there.
    static func isReady(_ snapshot: Snapshot, stored: PieceLedger.Stretch) -> Bool {
        snapshot.status == .readyToPlay && !snapshot.lacksPicture && stored.isEnough
    }
}
