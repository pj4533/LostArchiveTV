//
//  PackagerSession.swift
//  LostArchiveTV
//

#if canImport(Packager)
import Foundation
import os
import Packager

/// Why a film cannot be packaged. Missing bytes are not among these: they come as the error of the store.
enum PackagerError: Error, Equatable {
    /// It was read properly, but its pictures or its sound would have to be decoded by something that is not here.
    case notThisWay(String)
    /// A known container with contents that make no sense.
    case broken(String)
    case noMemory
    /// The system gives no encoder now, as always when the app is not on screen. The film is not to blame.
    case noEncoder
}

/// One film in the C library. Calls wait for each other on a queue of its own, and for the bytes of the film.
///
/// Cancelling the task of a call ends the call. The session stays good for the next one.
final class PackagerSession: @unchecked Sendable {
    struct Description: Sendable {
        let container: String
        let picture: String
        /// Nil for a film without sound.
        let sound: String?
        let copiesSound: Bool
        let soundTracks: Int
        /// There is a sound track, and nothing was found in it. The film plays without sound.
        let lacksSound: Bool
        /// The pictures become H.264. Only one film at a time should do that, see `ConverterTurn`.
        let convertsPicture: Bool
        /// Of the pictures in the film. Those of converted films can come out smaller, turned, or with another shape.
        let width: Int
        let height: Int
        /// How places in the film are found.
        let places: String
        /// The first picture of the piece that is played first, near the wanted start.
        let start: Double
        let firstPiece: Int
        /// When each piece begins, then the end of the film.
        let marks: [Double]
        let hasExactEnd: Bool

        var pieces: Int { marks.count - 1 }
        var seconds: Double { marks.last ?? 0 }
    }

    struct Piece: Sendable {
        /// Empty behind the end of the film.
        let data: Data
        let pictures: Int
        let sounds: Int
        let beginsWithKeyframe: Bool
        /// The end of the film, once it is known. Always known with an empty piece.
        let end: Double?
    }

    private let source: PackagerSource
    private let queue = DispatchQueue(label: "PackagerSession", qos: .userInitiated)
    /// Only used on the queue.
    private var session: OpaquePointer?
    private let converterMemory = OSAllocatedUnfairLock(initialState: 0)

    init(_ source: PackagerSource) { self.source = source }

    deinit {
        guard let session else { return }
        // The library calls the source no more after this
        queue.async { [source] in
            packager_close(session)
            source.stopLoadingAhead()
        }
    }

    // MARK: - Calls

    /// - Parameters:
    ///   - start: where playing is to begin. Pieces are laid out so that one begins there.
    ///   - converts: also open films whose pictures must be converted. Nothing is converted yet.
    func open(start: Double, statedSeconds: Double?, copiesAV1: Bool, converts: Bool) async throws -> Description {
        try await call { [self] in
            var callbacks = packager_source(
                context: Unmanaged.passUnretained(source).toOpaque(), size: source.size,
                read: { context, offset, buffer, count in
                    guard let context, let buffer else { return PACKAGER_BROKEN.rawValue }
                    return Unmanaged<PackagerSource>.fromOpaque(context).takeUnretainedValue().read(offset, into: buffer, Int(count))
                },
                is_cancelled: { context in
                    guard let context else { return true }
                    return Unmanaged<PackagerSource>.fromOpaque(context).takeUnretainedValue().isCancelled
                })
            var options = packager_options(start: start, stated_seconds: statedSeconds ?? 0, piece_seconds: 0, copies_av1: copiesAV1,
                                           converts: converts)
            var opened: OpaquePointer?
            var message = [CChar](repeating: 0, count: 240)
            let result = packager_open(&callbacks, &options, &opened, &message, message.count)
            guard let opened else { throw error(result, Self.text(message)) }
            if let session { packager_close(session) }
            session = opened
            return description(of: opened)
        }
    }

    /// What stands before the pieces. Of a film that is converted, this converts one picture.
    func header() async throws -> Data {
        try await call { [self] in
            guard let session else { throw PackagerError.broken("the film is not open") }
            var bytes = packager_bytes()
            let result = packager_header(session, &bytes)
            noteMemory(session)
            guard result == PACKAGER_OK else { throw error(result, String(cString: packager_message(session))) }
            return Self.data(bytes)
        }
    }

    /// Lets go of what converting needs. The next piece brings it back.
    func rest() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let session {
                    packager_rest(session)
                    noteMemory(session)
                }
                continuation.resume()
            }
        }
    }

    #if DEBUG
    /// What the system does while the app is not on screen: it takes the encoder away and refuses the next ones.
    func loseEncoder(refusals: Int = 0) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let session { packager_lose_encoder(session, Int32(refusals)) }
                continuation.resume()
            }
        }
    }
    #endif

    /// About how many bytes converting takes now. What the encoder of the system needs for itself is not known.
    var converterBytes: Int { converterMemory.withLock { $0 } }

    private func noteMemory(_ session: OpaquePointer) {
        let bytes = Int(packager_memory(session))
        converterMemory.withLock { $0 = bytes }
    }

    /// - Parameter alone: the player has not got the piece before this one.
    func piece(_ index: Int, alone: Bool) async throws -> Piece {
        try await call { [self] in
            guard let session else { throw PackagerError.broken("the film is not open") }
            var bytes = packager_bytes()
            var facts = packager_piece_facts()
            let result = packager_piece(session, Int32(index), alone, &bytes, &facts)
            noteMemory(session)
            guard result == PACKAGER_OK || result == PACKAGER_END else {
                throw error(result, String(cString: packager_message(session)))
            }
            let film = packager_describe(session)
            return Piece(data: Self.data(bytes), pictures: Int(facts.pictures), sounds: Int(facts.sounds),
                         beginsWithKeyframe: facts.begins_with_keyframe, end: film.has_exact_end ? film.seconds : nil)
        }
    }

    // MARK: - Around the library

    private func call<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let job = PackagerSource.Job()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [source] in
                    continuation.resume(with: Result {
                        try source.begin(job)
                        defer { source.end() }
                        return try work()
                    })
                }
            }
        } onCancel: { [source] in
            source.cancel(job)
        }
    }

    private func error(_ result: packager_result, _ message: String) -> Error {
        switch result {
        case PACKAGER_NOT_THIS_WAY: PackagerError.notThisWay(message)
        case PACKAGER_NO_MEMORY: PackagerError.noMemory
        case PACKAGER_NO_ENCODER: PackagerError.noEncoder
        case PACKAGER_CANCELLED, PACKAGER_NEEDS_BYTES: source.failure ?? CancellationError()
        default: PackagerError.broken(message)
        }
    }

    private func description(of session: OpaquePointer) -> Description {
        let film = packager_describe(session)
        let sound = String(cString: film.sound)
        return Description(container: String(cString: film.container), picture: String(cString: film.picture),
                           sound: sound.isEmpty ? nil : sound, copiesSound: film.copies_sound, soundTracks: Int(film.sound_tracks),
                           lacksSound: film.lacks_sound, convertsPicture: film.converts_picture,
                           width: Int(film.width), height: Int(film.height), places: String(cString: film.places),
                           start: film.start, firstPiece: Int(film.first_piece),
                           marks: (0...max(0, film.pieces)).map { packager_piece_start(session, $0) }, hasExactEnd: film.has_exact_end)
    }

    /// Takes the memory over. Foundation releases it with `free`.
    private static func data(_ bytes: packager_bytes) -> Data {
        guard let start = bytes.data else { return Data() }
        return Data(bytesNoCopy: start, count: bytes.count, deallocator: .free)
    }

    private static func text(_ message: [CChar]) -> String {
        String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
#endif
