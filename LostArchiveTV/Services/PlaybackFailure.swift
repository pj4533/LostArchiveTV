//
//  PlaybackFailure.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import VideoToolbox

/// Why a video could not be loaded or played. The single classifier for every error the queue sees.
enum PlaybackFailure: Error, Equatable {
    /// The item was removed, is private or never existed.
    case itemUnavailable
    /// The item exists but holds no video that iOS can play.
    case noPlayableFile
    /// The server has no such file.
    case fileMissing
    case undecodable
    /// Decoding failed. Either the file is broken, or the device had no decoder left and did not say so.
    case decodeFailed
    /// The device has no decoder or memory left. That is never the video's fault.
    case noResources
    /// The file opens, but holds no picture that iOS can show: an unknown kind of video, or only sound.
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

    enum Recovery { case skip, retry }

    /// Trouble with the network or the device can pass, so it is worth retrying. Anything else will fail again.
    var recovery: Recovery {
        switch self {
        case .itemUnavailable, .noPlayableFile, .fileMissing, .undecodable, .decodeFailed, .noPicture, .noPictureHere: return .skip
        case .timedOut, .offline, .server, .badAnswer, .noResources, .unknown: return .retry
        }
    }

    /// Trying the same file again cannot give another answer. Other lasting faults could still be the server's.
    var isCertain: Bool {
        switch self {
        case .itemUnavailable, .fileMissing, .noPicture: return true
        default: return false
        }
    }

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
        case 401, 403: return .itemUnavailable
        default: return .server(status)
        }
    }

    private static func classify(_ error: NSError, depth: Int) -> PlaybackFailure {
        if let status = error.userInfo["HTTPStatusCode"] as? Int { return classify(httpStatus: status) }
        let known = classifyCode(error)
        if let known, known != .decodeFailed { return known }
        if depth < 5, let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            let inner = classify(underlying, depth: depth + 1)
            if case .unknown = inner {} else { return inner }
        }
        if let known { return known }
        // AVFoundation reports a page that is not a video as a bad format or a badly configured server. Check the
        // underlying error first, because it can name the real cause, such as a missing file.
        if error.domain == AVFoundationErrorDomain,
           [AVError.fileFormatNotRecognized.rawValue, AVError.serverIncorrectlyConfigured.rawValue].contains(error.code) {
            return .undecodable
        }
        return .unknown("\(error.domain)_\(error.code)")
    }

    private static func classifyCode(_ error: NSError) -> PlaybackFailure? {
        switch error.domain {
        case NSURLErrorDomain:
            switch error.code {
            case NSURLErrorTimedOut: return .timedOut
            case NSURLErrorFileDoesNotExist, NSURLErrorBadURL, NSURLErrorUnsupportedURL: return .fileMissing
            case NSURLErrorNoPermissionsToReadFile, NSURLErrorUserAuthenticationRequired: return .itemUnavailable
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
            case AVError.decoderNotFound.rawValue, AVError.failedToParse.rawValue,
                 AVError.fileFailedToParse.rawValue,
                 AVError.undecodableMediaData.rawValue, AVError.fileTypeDoesNotSupportSampleReferences.rawValue:
                return .undecodable
            default: return nil
            }
        case NSOSStatusErrorDomain:
            switch OSStatus(truncatingIfNeeded: error.code) {
            case kVTVideoDecoderNotAvailableNowErr, kVTAllocationFailedErr, kVTVideoDecoderRemovedErr: return .noResources
            case kVTVideoDecoderBadDataErr, kVTVideoDecoderUnsupportedDataFormatErr: return .undecodable
            default: return nil
            }
        case "CoreMediaErrorDomain":
            switch error.code {
            case -12938: return .fileMissing       // HTTP 404
            case -12660: return .itemUnavailable   // HTTP 403
            default: return nil
            }
        default: return nil
        }
    }
}
