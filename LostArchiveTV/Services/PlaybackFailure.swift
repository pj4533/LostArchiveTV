//
//  PlaybackFailure.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import VideoToolbox

/// Why a video could not be loaded or played. The single classifier for every error the queue sees.
///
/// None of them proves anything against a video, see `Proof`. They only say what to try next.
enum PlaybackFailure: Error, Equatable {
    /// The Archive says that it took the item down.
    case itemIsDark
    /// The metadata service answered, but without a list of files.
    case itemMissing
    /// The complete list of files of the item has no video in it.
    case noVideoInItem
    /// The servers give the videos of this item to nobody, and the metadata says so.
    case everyVideoPrivate
    /// There is a video, and this build has no way to play it.
    case needs(Need)
    /// The server has no such file. Another one may have it, or this one again in a minute.
    case fileMissing
    /// The server does not give the file to this client: 401 or 403. A client that is blocked gets that for everything.
    case refused(Int)
    /// Not a file that can be played this way. The player says the same about a page that came in place of the file.
    case wrongMethod
    case undecodable
    /// Decoding failed. Either the file is broken, or the device had no decoder left and did not say so.
    case decodeFailed
    /// The device has no decoder or memory left. That is never the video's fault.
    case noResources
    /// The file opens, but this way shows no picture: an unknown kind of video, or only sound.
    case noPicture
    /// Everything is loaded, and still there is no picture at this place. There may be one elsewhere in the file.
    case noPictureHere
    /// Metadata or the first video data did not arrive in time.
    case timedOut
    case offline
    case server(Int)
    /// The server answered, but with something other than what was asked for, such as a maintenance page.
    case badAnswer
    case unknown(String)

    /// What the failure is about, and so what can help.
    enum Subject {
        /// What the metadata says about the item. Only a proof can end this.
        case item
        /// The server says that it has no such file, or not for this client. Asked again later, and at other servers.
        case absence
        /// The file is here, and cannot be played this way. The same again would end the same.
        case method
        /// The network, the servers, or something nobody knows. Can pass, so it is tried for ever.
        case trouble
        case device
    }

    var subject: Subject {
        switch self {
        case .itemIsDark, .itemMissing, .noVideoInItem, .everyVideoPrivate, .needs: return .item
        case .fileMissing, .refused: return .absence
        case .wrongMethod, .undecodable, .decodeFailed, .noPicture, .noPictureHere: return .method
        case .noResources: return .device
        case .timedOut, .offline, .server, .badAnswer, .unknown: return .trouble
        }
    }

    /// The way of playing has failed with everything it needed, or is not in this build. The same again would end the same.
    var isAboutTheWay: Bool { subject == .method || subject == .item }

    /// The server or the way to it is in trouble, and not the file or the device.
    var isServerTrouble: Bool {
        switch self {
        case .offline, .server, .badAnswer: return true
        default: return false
        }
    }

    /// Short, stable text for `EVT` log lines.
    var logName: String {
        switch self {
        case .server(let code): return "server_\(code)"
        case .refused(let status): return "refused_\(status)"
        case .needs: return "needs"
        case .unknown(let detail): return "unknown_\(detail)"
        default: return "\(self)"
        }
    }

    init(_ error: Error?) {
        guard let error else {
            self = .unknown("none")
            return
        }
        if let failure = error as? PlaybackFailure {
            self = failure
        } else if let networkError = error as? NetworkError {
            self = Self.classify(networkError)
        } else {
            self = Self.classify(error as NSError, depth: 0)
        }
    }

    private static func classify(_ error: NetworkError) -> PlaybackFailure {
        switch error {
        case .timeout: return .timedOut
        case .noInternetConnection, .connectionError: return .offline
        case .serverError(let status, _): return classify(httpStatus: status)
        case .invalidURL: return .fileMissing
        case .invalidResponse, .noData: return .badAnswer
        case .parsingError: return .unknown("unreadable")
        }
    }

    static func classify(httpStatus status: Int) -> PlaybackFailure {
        switch status {
        case 404, 410: return .fileMissing
        case 401, 403: return .refused(status)
        default: return .server(status)
        }
    }

    private static func classify(_ error: NSError, depth: Int) -> PlaybackFailure {
        if let status = error.userInfo["HTTPStatusCode"] as? Int { return classify(httpStatus: status) }
        let known = classifyCode(error)
        // An error about the file can have another one beneath it that names the real cause, such as a missing file
        if let known, known.subject != .method { return known }
        if depth < 5, let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            let inner = classify(underlying, depth: depth + 1)
            if case .unknown = inner {} else { return inner }
        }
        if let known { return known }
        // A server that does not send parts of files, as with most error pages
        if error.domain == AVFoundationErrorDomain, error.code == AVError.serverIncorrectlyConfigured.rawValue { return .badAnswer }
        return .unknown("\(error.domain)_\(error.code)")
    }

    /// An old decoder's "bad data" (`codecBadDataErr`), seen with kinds of video that it does not know.
    private static let badData: OSStatus = -8969

    private static func classifyCode(_ error: NSError) -> PlaybackFailure? {
        switch error.domain {
        case NSURLErrorDomain:
            switch error.code {
            case NSURLErrorTimedOut: return .timedOut
            case NSURLErrorFileDoesNotExist, NSURLErrorBadURL, NSURLErrorUnsupportedURL: return .fileMissing
            case NSURLErrorUserAuthenticationRequired: return .refused(401)
            case NSURLErrorNoPermissionsToReadFile: return .refused(403)
            case NSURLErrorBadServerResponse, NSURLErrorResourceUnavailable: return .server(error.code)
            case NSURLErrorCancelled, NSURLErrorUnknown: return nil
            default: return .offline
            }
        case NSCocoaErrorDomain:
            return [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) ? .fileMissing : nil
        case NSPOSIXErrorDomain:
            return error.code == Int(ENOENT) ? .fileMissing : nil
        case AVFoundationErrorDomain:
            switch error.code {
            case AVError.decodeFailed.rawValue: return .decodeFailed
            case AVError.decoderTemporarilyUnavailable.rawValue, AVError.outOfMemory.rawValue,
                 AVError.mediaServicesWereReset.rawValue, AVError.operationInterrupted.rawValue:
                return .noResources
            case AVError.undecodableMediaData.rawValue: return .undecodable
            case AVError.decoderNotFound.rawValue, AVError.failedToParse.rawValue, AVError.fileFailedToParse.rawValue,
                 AVError.fileFormatNotRecognized.rawValue, AVError.fileTypeDoesNotSupportSampleReferences.rawValue:
                return .wrongMethod
            default: return nil
            }
        case NSOSStatusErrorDomain:
            switch OSStatus(truncatingIfNeeded: error.code) {
            case kVTVideoDecoderNotAvailableNowErr, kVTAllocationFailedErr, kVTVideoDecoderRemovedErr: return .noResources
            case kVTVideoDecoderBadDataErr, kVTVideoDecoderUnsupportedDataFormatErr: return .undecodable
            case badData: return .wrongMethod
            default: return nil
            }
        case "CoreMediaErrorDomain":
            switch error.code {
            case -12938: return .fileMissing       // HTTP 404
            case -12660: return .refused(403)
            case Int(badData): return .wrongMethod
            default: return nil
            }
        default: return nil
        }
    }
}
