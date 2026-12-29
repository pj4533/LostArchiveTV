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

        /// The first missing piece could not be made. Nobody waits for it, and nothing comes unless somebody tries again.
        var failure: FilmFailure?

        /// AVPlayer starts only when it has two fragments.
        static let neededPieces = 2

        /// Whether a film can start from here.
        var isEnough: Bool { reachesEnd || (pieces >= Self.neededPieces && seconds >= SlotReadiness.neededSeconds) }
    }

    private enum Mark: Equatable {
        case none, asked, built, failed(FilmFailure)

        var failure: FilmFailure? { if case .failed(let failure) = self { failure } else { nil } }
    }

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
    ///
    /// - Parameter again: somebody tries again to make one that failed. A player that only asks once more changes nothing: it does that
    ///   for minutes, with the last picture standing still.
    func ask(_ piece: Int, again: Bool = false) {
        state.withLock { state in
            guard state.marks.indices.contains(piece), state.marks[piece] == .none || again && state.marks[piece].failure != nil else { return }
            state.marks[piece] = .asked
        }
    }

    /// The piece cannot be made, although nothing is missing that will still come. An interruption is no such failure.
    func failed(_ piece: Int, _ error: Error) {
        let failure = FilmFailure(error)
        guard failure != .interrupted else { return }
        state.withLock { state in
            guard state.marks.indices.contains(piece), state.marks[piece] != .built else { return }
            state.marks[piece] = .failed(failure)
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

    /// The pieces that a start at this moment takes, whether they are there or not.
    func needed(from seconds: Double) -> Range<Int> {
        state.withLock { state in
            guard !state.ends.isEmpty else { return 0..<0 }
            let first = Self.piece(at: seconds, state)
            let last = state.ends[first...].firstIndex { $0 - max(0, seconds) >= SlotReadiness.neededSeconds } ?? state.ends.endIndex - 1
            return first..<min(max(last + 1, first + Stretch.neededPieces), state.ends.endIndex)
        }
    }

    func stretch(from seconds: Double) -> Stretch {
        state.withLock { state in
            guard !state.ends.isEmpty else { return Stretch(isAwaited: true) }
            let first = Self.piece(at: seconds, state)
            let gap = state.marks[first...].firstIndex { $0 != .built } ?? state.marks.endIndex
            guard gap > first else { return Stretch(isAwaited: state.marks[gap] == .asked, failure: state.marks[gap].failure) }
            let isWhole = gap == state.marks.endIndex
            return Stretch(seconds: max(0, state.ends[gap - 1] - max(0, seconds)), pieces: gap - first,
                           reachesEnd: isWhole, isAwaited: !isWhole && state.marks[gap] == .asked,
                           failure: isWhole ? nil : state.marks[gap].failure)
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
