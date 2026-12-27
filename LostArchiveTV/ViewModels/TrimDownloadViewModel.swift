//
//  TrimDownloadViewModel.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Loads the video that is about to be trimmed into a file.
@MainActor
final class TrimDownloadViewModel: ObservableObject {
    @Published private(set) var progress: Float = 0
    @Published private(set) var errorMessage: String?
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "trimming")
    private var download: Task<Void, Never>?
    private var begin: (() -> Void)?
    /// Where an address is really asked. Only different in a Debug build that plays the fixed list of a server on the Mac.
    private let address: (URL) -> URL
    
    init(address: @escaping (URL) -> URL = TrimDownloadViewModel.usualAddress) {
        self.address = address
    }
    
    nonisolated static func usualAddress(_ url: URL) -> URL {
        #if DEBUG
        return FixedFeed.active?.local(url) ?? url
        #else
        return url
        #endif
    }
    
    /// Starts the download, unless it was started before.
    /// - Parameters:
    ///   - identifier: the item that is playing
    ///   - source: what is playing. Without it, the first playable file of the item is used.
    ///   - onComplete: called with the local file. Not called after an error or `cancel()`.
    func start(identifier: String?, source: ClipSource?, onComplete: @escaping (ClipFile) -> Void) {
        guard begin == nil else { return }
        begin = { [weak self] in self?.run(identifier: identifier, source: source, onComplete: onComplete) }
        begin?()
    }
    
    /// Starts again after an error.
    func retry() {
        guard errorMessage != nil else { return }
        errorMessage = nil
        progress = 0
        begin?()
    }
    
    private func run(identifier: String?, source: ClipSource?, onComplete: @escaping (ClipFile) -> Void) {
        download = Task {
            do {
                let file = try await BackgroundTime.extend("Trim download") {
                    switch source {
                    case .film(let clip): try await writeFile(clip)
                    case .file(let url): ClipFile(url: try await downloadFile(identifier: identifier, videoURL: url), seconds: nil)
                    case nil: ClipFile(url: try await downloadFile(identifier: identifier, videoURL: nil), seconds: nil)
                    }
                }
                if Task.isCancelled {
                    // It finished just before it was cancelled
                    try? FileManager.default.removeItem(at: file.url)
                } else {
                    onComplete(file)
                }
            } catch {
                guard !Task.isCancelled else { return }
                logger.error("Video download for trimming failed: \(String(describing: error))")
                errorMessage = error.localizedDescription
            }
        }
    }
    
    /// Stops the download and deletes what was downloaded so far.
    func cancel() {
        download?.cancel()
    }
    
    private func writeFile(_ clip: FilmClip) async throws -> ClipFile {
        let release = clip.hold()
        defer { release() }
        do {
            return try await ClipFile.write(clip.film, around: clip.place, progress: { [weak self] fraction in
                Task { @MainActor in self?.progress = Float(fraction) }
            })
        } catch let error where error is CocoaError || error is CancellationError || (error as NSError).domain == NSPOSIXErrorDomain {
            throw error
        } catch {
            // The rest are notes about formats and servers, not for the user
            logger.error("A part of a film could not be written: \(String(describing: error))")
            throw DownloadError.unreadable
        }
    }
    
    private func downloadFile(identifier: String?, videoURL: URL?) async throws -> URL {
        guard let identifier else { throw DownloadError.noVideo }
        
        var source = videoURL
        if source == nil {
            let archiveService = ArchiveService()
            let metadata = try await archiveService.fetchMetadata(for: identifier)
            if let file = await archiveService.findPlayableFiles(in: metadata).first {
                source = await archiveService.getFileDownloadURL(for: file, identifier: identifier)
            }
        }
        guard let source else { throw DownloadError.noPlayableFile }
        
        let address = address(source)
        var request = URLRequest(url: address)
        // The login cookie is for archive.org only
        if address == source, EnvironmentService.shared.hasArchiveCookie {
            request.allHTTPHeaderFields = ["Cookie": EnvironmentService.shared.archiveCookie]
        }
        
        logger.debug("Downloading for trimming: \(source.lastPathComponent)")
        let destination = TrimmedVideoFile.makeDownloadURL()
        do {
            let transfer = try FileTransfer(to: destination) { [weak self] fraction in
                Task { @MainActor in self?.progress = Float(fraction) }
            }
            try await transfer.run(request)
            let size = try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? UInt64 ?? 0
            guard size > 0 else { throw DownloadError.emptyFile }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
    
    fileprivate enum DownloadError: LocalizedError {
        case noVideo, noPlayableFile, emptyFile, unreadable, serverError(Int)
        
        var errorDescription: String? {
            switch self {
            case .noVideo: return "No video selected for trimming"
            case .noPlayableFile: return "Could not find playable file"
            case .emptyFile: return "Downloaded file is empty"
            case .unreadable: return "The video could not be loaded"
            case .serverError(let status): return "Download failed with HTTP status: \(status)"
            }
        }
    }
}

/// Writes one response to a file as it arrives.
///
/// Not a download task: when one is cancelled, the system leaves its partial file in the temporary directory,
/// and the app cannot tell which file that is.
///
/// Unchecked because the session calls the delegate methods one at a time, and the rest is set before it starts.
private final class FileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Not the shared session: the app cancels everything in that one when it goes to the background.
    private static let session = URLSession(configuration: .default)
    
    private let file: FileHandle
    private let onProgress: @Sendable (Double) -> Void
    /// Has no elements. It remembers how the transfer ended, even if that was before anyone waited for it.
    private let (end, endContinuation) = AsyncThrowingStream<Never, Error>.makeStream()
    private var failure: Error?
    private var reportedPercent = 0
    
    init(to destination: URL, onProgress: @escaping @Sendable (Double) -> Void) throws {
        try Data().write(to: destination)
        file = try FileHandle(forWritingTo: destination)
        self.onProgress = onProgress
    }
    
    func run(_ request: URLRequest) async throws {
        let task = Self.session.dataTask(with: request)
        task.delegate = self
        try await withTaskCancellationHandler {
            task.resume()
            for try await _ in end {}
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
    }
    
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
            failure = TrimDownloadViewModel.DownloadError.serverError(status)
            return .cancel
        }
        return .allow
    }
    
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            try file.write(contentsOf: data)
        } catch {
            failure = error // The disk is full, for example
            dataTask.cancel()
            return
        }
        
        guard dataTask.countOfBytesExpectedToReceive > 0 else { return }
        let fraction = Double(dataTask.countOfBytesReceived) / Double(dataTask.countOfBytesExpectedToReceive)
        if Int(fraction * 100) > reportedPercent {
            reportedPercent = Int(fraction * 100)
            onProgress(fraction)
        }
    }
    
    /// A whole video must not go into the cache as well
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse
    ) async -> CachedURLResponse? {
        nil
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file.close()
        endContinuation.finish(throwing: failure ?? error)
    }
}
