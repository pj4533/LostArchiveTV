//
//  MediaProbe.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Finds out what a file is from its first 64 kB, and a few more where the index lies elsewhere.
///
/// It never fails a lookup. Without an answer in time, or when the task is cancelled, the kind stays what the metadata says. Nothing
/// that is known to play directly should wait for it.
struct MediaProbe: Sendable {
    static let headBytes: Int64 = 65_536
    /// How much of the end is searched for an index that nothing leads to, one after the other. The index of a long film can be
    /// larger. Then the file stays unknown, which is no verdict.
    private static let tails: [Int64] = [65_536, 1 << 20, 4 << 20]
    /// No video is smaller.
    private static let fewBytes: Int64 = 256

    /// Seconds. The store itself would ask for ever.
    var patience = 15.0

    /// - Parameter stored: the same file for the byte store.
    func kind(of file: ArchiveFile, stored: StoreFile, store: RangeStore = .shared, priority: StorePriority = .stock) async -> MediaKind {
        let guess = MediaKind(guessing: file), patience = patience
        let found = await withTaskGroup(of: MediaKind?.self) { group in
            group.addTask { await Self.look(guess, stored, store, priority) }
            group.addTask {
                try? await Task.sleep(for: .seconds(patience))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return found ?? guess
    }

    private static func look(_ guess: MediaKind, _ file: StoreFile, _ store: RangeStore, _ priority: StorePriority) async -> MediaKind? {
        do {
            return try await read(guess, file, store, priority)
        } catch RangeStoreError.changed(let size) where size > 0 {
            // The metadata is older than the file
            return try? await read(guess, file.resized(to: size), store, priority)
        } catch {
            if !Task.isCancelled { Logger.network.info("No first bytes of a file: \(String(describing: error), privacy: .public)") }
            return nil
        }
    }

    private static func read(_ guess: MediaKind, _ file: StoreFile, _ store: RangeStore, _ priority: StorePriority) async throws -> MediaKind {
        let size = try await store.size(of: file, priority: priority)
        let source = StoredIndex(StoredFile(store: store, file: file, priority: { priority }), size: size)
        return try await withTaskCancellationHandler {
            try await examine(source, size: size, guess: guess)
        } onCancel: {
            // Its loads are shared and do not end with the reader
            Task { await source.stop() }
        }
    }

    // MARK: - The bytes

    /// Throws only what the source throws.
    static func examine(_ source: any ByteRangeReader, size: Int64, guess: MediaKind) async throws -> MediaKind {
        let head = MediaHead(try await source.exactly(0..<min(size, headBytes)))
        var kind = MediaKind(container: .unknown, level: .firstBytes)
        if size < fewBytes {
            kind.findings = [.nothingInside]
        } else if head.isMP4 {
            let outline = try await MP4Outline.read(source, size: size)
            if outline.index == nil, outline.findings.isEmpty, let found = try await indexAtEnd(source, size) {
                kind = MediaKind(found, outline.isQuickTime ? .quickTime : .mp4)
            } else {
                kind = MediaKind(outline, outline.isQuickTime ? .quickTime : .mp4)
            }
        } else if let known = head.kind {
            kind = known
        } else if let found = try await indexAtEnd(source, size) {
            // The brand was in the bytes that are lost
            kind = MediaKind(found, guess.container == .quickTime ? .quickTime : .mp4)
            kind.findings.insert(head.isWebPage ? .startOverwritten : .endOnly)
        } else if head.isWebPage {
            kind.findings = [.startOverwritten]
        } else if head.isZero {
            kind.findings = [.zerosAtStart]
        }
        kind.fileBytes = size
        return kind
    }

    private static func indexAtEnd(_ source: any ByteRangeReader, _ size: Int64) async throws -> MP4Outline? {
        for length in tails {
            let start = max(0, size - length), tail = MediaHead(try await source.exactly(start..<size))
            var place = 0
            while let at = tail.find(Array("moov".utf8), from: place) {
                place = at + 4
                guard at >= 4, ["mvhd", "cmov"].contains(tail.text(at + 8, 4)) else { continue }
                if let outline = try await MP4Outline.read(source, size: size, indexAt: start + Int64(at) - 4) { return outline }
            }
            if start == 0 { break }
        }
        return nil
    }
}

private extension MediaKind {
    init(_ outline: MP4Outline, _ container: Container) {
        self.init(container: container, level: .firstBytes, picture: outline.picture, sound: outline.sound, index: outline.index,
                  missingAtEnd: outline.missingAtEnd, findings: outline.findings)
    }
}

extension MediaKind {
    /// What the metadata lets one expect.
    init(guessing file: ArchiveFile) {
        self.init(container: Self.container(of: file), level: .metadata, fileBytes: file.byteCount)
    }

    private static func container(of file: ArchiveFile) -> Container {
        let named = named(file)
        if let worded = worded(file) {
            // "MPEG4" and "h.264" are the Archive's words for the pictures, in whatever file they are. A name that says AVI knows
            // more about the file. Taken for an MP4 file it went to the player first, which needs most of the file to give up.
            return isNamedAgainstItsWord(file) ? named ?? worded : worded
        }
        return named ?? .unknown
    }

    /// The format says pictures that are found in MP4 files, and the name says a file of another kind. The name is believed. But
    /// as long as nothing is switched on that plays such a file, it is tried as before, see `MethodRouter.routes`.
    static func isNamedAgainstItsWord(_ file: ArchiveFile) -> Bool {
        guard worded(file) == .mp4, let named = named(file) else { return false }
        return ![.mp4, .quickTime].contains(named)
    }

    /// What the format alone lets one expect of a file that `isNamedAgainstItsWord`.
    init(believingTheWordOf file: ArchiveFile) {
        self.init(container: Self.worded(file) ?? .unknown, level: .metadata, fileBytes: file.byteCount)
    }

    /// What the format says. Nil when it says nothing.
    private static func worded(_ file: ArchiveFile) -> Container? {
        let word = (file.format ?? "").lowercased()
        // The first that fits. "h.264/MPEG2-TS" has to come before "h.264"
        let words: [(String, Container)] = [
            ("mpeg2-ts", .transport), ("h.264", .mp4), ("mpeg4", .mp4), ("hevc", .mp4), ("3gp", .mp4), ("quicktime", .quickTime),
            ("matroska", .matroska), ("webm", .matroska), ("windows media", .windowsMedia), ("flash video", .flash), ("ogg", .ogg),
            ("real media", .realMedia), ("iso image", .discImage), ("mpeg1", .mpegProgram), ("mpeg2", .mpegProgram), ("vob", .mpegProgram),
            ("cinepack", .avi), ("divx", .avi),
        ]
        return words.first { word.hasPrefix($0.0) || word.hasSuffix($0.0) }?.1
    }

    /// What the ending of the name says. Nil when it says nothing.
    private static func named(_ file: ArchiveFile) -> Container? {
        switch (file.name as NSString).pathExtension.lowercased() {
        case "mp4", "m4v": return .mp4
        case "mov", "qt": return .quickTime
        case "ts", "m2ts", "mts": return .transport
        case "mkv", "webm": return .matroska
        case "wmv", "asf": return .windowsMedia
        case "flv", "f4v": return .flash
        case "ogv", "ogm": return .ogg
        case "mpg", "mpeg", "vob", "m2v", "mp2v": return .mpegProgram
        case "iso", "cdr": return .discImage
        case "avi", "divx": return .avi
        case "rm", "rmvb": return .realMedia
        default: return nil
        }
    }
}
