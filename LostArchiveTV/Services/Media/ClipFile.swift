//
//  ClipFile.swift
//  LostArchiveTV
//

import Foundation
import OSLog
import os

/// What the trim screen opens.
enum ClipSource: Sendable {
    /// The file itself, whole. For everything that AVFoundation reads.
    case file(URL)
    /// A film that only plays in pieces.
    case film(FilmClip)
}

struct FilmClip: Sendable {
    let film: any ClipPieces
    /// Where the user is in the film, in seconds.
    let place: Double
    /// Called when writing begins, and its result when writing has ended, however it ends. In between, the film must not be closed and
    /// the byte store must go on loading, also when the user leaves the app.
    var hold: @MainActor @Sendable () -> @MainActor @Sendable () -> Void = { {} }
}

/// Part of a film as an ordinary MP4 file: for the trim screen, which knows nothing of pieces. Pictures and sound are copied.
///
/// All times are written anew. The file begins at 0 with the first picture of the part, and the sound that belongs to it.
struct ClipFile: Sendable {
    let url: URL
    /// The part of the film that is in the file. Nil when it is the whole one.
    let seconds: Range<Double>?

    /// More would take too long to load, and too much room.
    static let longest = 600.0
    /// Units per second of the times of the file.
    private static let clock = 90_000

    /// The part of a film to load: all of it, or ten minutes around a place. Begins and ends where pieces do.
    static func window(_ marks: [Double], around place: Double, longest: Double = longest) -> Range<Int> {
        guard let end = marks.last, marks.count > 1 else { return 0..<0 }
        guard end - marks[0] > longest else { return 0..<marks.count - 1 }
        let from = min(max(marks[0], place - longest / 2), end - longest)
        // Every piece that has something of the part, so nothing is missing at the end of a film
        let first = max(0, marks.countUpTo(from) - 1), last = marks.dropLast().countBelow(from + longest)
        return first..<max(first + 1, last)
    }

    /// Loads the part of the film around a place, and writes it to a new file.
    ///
    /// Waits for bytes as long as it takes, also through `RangeStore.suspend()`. Whoever has had enough cancels the task. Then, and
    /// after an error, no file is left.
    ///
    /// - Parameters:
    ///   - free: the room on the disk of a folder.
    ///   - progress: gets the share that is written.
    /// - Throws: `CocoaError.fileWriteOutOfSpace` before anything is loaded when the clip would not fit, or the error of the film.
    static func write(_ shared: any ClipPieces, around place: Double, longest: Double = longest, free: (URL) -> Int64? = FreeSpace.bytes,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ClipFile {
        let own = await shared.ownForClip(), film = own ?? shared
        defer { if let own { Task { await own.finish() } } }
        let marks = try await unlessCancelled { try await film.clipMarks() }, window = window(marks, around: place, longest: longest)
        guard !window.isEmpty else { throw MP4Error.damaged("a film without pieces") }
        let length = marks[window.upperBound] - marks[window.lowerBound]

        let url = TrimmedVideoFile.makeDownloadURL()
        let expected = Double(try await unlessCancelled { try await film.clipBytes() }) * length / max(length, marks[marks.count - 1] - marks[0])
        // The selection is saved as a second file
        if let free = free(url.deletingLastPathComponent()), Double(free) < 2 * expected { throw CocoaError(.fileWriteOutOfSpace) }

        do {
            var writer = try ClipWriter(url, header: try await unlessCancelled { try await film.clipHeader() })
            defer { writer.close() }
            try await read(window, of: film) { piece, data in
                try writer.add(data)
                progress((marks[piece + 1] - marks[window.lowerBound]) / length)
            }
            // The end of some films is only known now
            let now = try await film.clipMarks()
            let seconds = try writer.finish(from: marks[window.lowerBound], to: now[min(window.upperBound, now.count - 1)], clock: clock)
            Logger.files.info("Wrote \(seconds.upperBound - seconds.lowerBound, format: .fixed(precision: 1)) s of a film from \(seconds.lowerBound, format: .fixed(precision: 1)) s on")
            return ClipFile(url: url, seconds: seconds)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Several pieces load at once, and `use` gets them in their order.
    private static func read(_ window: Range<Int>, of film: any ClipPieces, use: (Int, Data) throws -> Void) async throws {
        let most = max(1, film.clipLoads)
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var asked = window.lowerBound, next = window.lowerBound, waiting: [Int: Data] = [:], hasBegun = false
            while next < window.upperBound {
                while asked < min(next + most, window.upperBound) {
                    let piece = asked, isFirst = !hasBegun
                    group.addTask { (piece, try await unlessCancelled { try await film.clipPiece(piece, isFirst: isFirst) }) }
                    asked += 1
                }
                guard let (piece, data) = try await group.next() else { break }
                waiting[piece] = data
                while let data = waiting.removeValue(forKey: next) {
                    try Task.checkCancellation()
                    try use(next, data)
                    hasBegun = hasBegun || !data.isEmpty
                    next += 1
                }
            }
        }
    }

    /// Ends at once when the task is cancelled. A film shares its work with others who may still need it, so it can go on waiting for
    /// a silent server after that; it stops when the film is closed.
    private static func unlessCancelled<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let waiting = OSAllocatedUnfairLock<CheckedContinuation<Value, Error>?>(initialState: nil)
        let task = Task { try await work() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.withLock { $0 = continuation }
                @Sendable func finish(_ result: Result<Value, Error>) {
                    waiting.withLock { waiting in defer { waiting = nil }; return waiting }?.resume(with: result)
                }
                Task { finish(await task.result) }
                // It may have been cancelled before anybody could be told
                if Task.isCancelled { finish(.failure(CancellationError())) }
            }
        } onCancel: {
            task.cancel()
            waiting.withLock { waiting in defer { waiting = nil }; return waiting }?.resume(throwing: CancellationError())
        }
    }
}
