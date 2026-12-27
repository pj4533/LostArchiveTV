//
//  FilmFailure.swift
//  LostArchiveTV
//

import Foundation

/// What an error of a stored film means for the video. No error of a store, a film or the server in the app proves anything
/// against a video.
enum FilmFailure: Error, Equatable {
    /// Read properly, and this method cannot play it. The same again would end the same.
    case wrongMethod
    /// Properly read as well, but there is no picture where it was to begin.
    case decodeFailed
    /// Memory is short. Says nothing about the method.
    case noResources
    /// No server has the file.
    case fileMissing
    /// The servers do not give the file to this client.
    case refused(Int)
    /// The file on the servers is another one than the metadata say, so the next lookup must be a fresh one.
    case replaced
    /// Something nobody expects. Can pass.
    case unknown(String)
    /// Not a failure: the app was in the background, or the task was cancelled. Try again after `FilmSessions.whenResumed()`.
    case interrupted
    /// Not a failure: the picture cannot be had without a player. AVPlayer has decoders that nobody else gets.
    case needsPlayer

    init(_ error: Error) {
        switch error {
        case let error as FilmFailure: self = error
        case is MP4Error: self = .wrongMethod
        case let error as RangeStoreError: self = Self.reading(error)
        case let error as FirstPicture.Failure:
            switch error {
            case .noDecoder: self = .needsPlayer
            case .notDecoded: self = .decodeFailed
            }
        case is CancellationError, MediaServer.Failure.suspended, MediaPort.Failure.closed: self = .interrupted
        default: self = Self.packaging(error) ?? .unknown(Self.name(error))
        }
    }

    private static func reading(_ error: RangeStoreError) -> FilmFailure {
        switch error {
        case .refused(let statuses):
            // The lowest is the one that says most: 401 or 403 before 416
            let others = statuses.values.filter { $0 != 404 && $0 != 410 }
            return others.min().map(FilmFailure.refused) ?? .fileMissing
        case .changed: return .replaced
        case .outside, .noAddress: return .fileMissing
        }
    }

    private static func packaging(_ error: Error) -> FilmFailure? {
        #if canImport(Packager)
        guard let error = error as? PackagerError else { return nil }
        switch error {
        case .notThisWay, .broken: return .wrongMethod
        // The system gives no encoder now. Like memory, that says nothing about the film or the method
        case .noMemory, .noEncoder: return .noResources
        }
        #else
        return nil
        #endif
    }

    private static func name(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain)_\(error.code)"
    }
}
