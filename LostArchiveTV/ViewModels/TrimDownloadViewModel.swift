//
//  TrimDownloadViewModel.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Downloads the video that is about to be trimmed.
@MainActor
final class TrimDownloadViewModel: ObservableObject {
    @Published private(set) var progress: Float = 0
    @Published private(set) var errorMessage: String?
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "trimming")
    private var download: Task<Void, Never>?
    
    /// Starts the download, unless it was started before.
    /// - Parameters:
    ///   - identifier: the item that is playing
    ///   - videoURL: the file that is playing. Without it, the first playable file of the item is used.
    ///   - onComplete: called with the local file. Not called after an error or `cancel()`.
    func start(identifier: String?, videoURL: URL?, onComplete: @escaping (URL) -> Void) {
        guard download == nil else { return }
        
        download = Task {
            do {
                let file = try await downloadFile(identifier: identifier, videoURL: videoURL)
                if Task.isCancelled {
                    // It finished just before it was cancelled
                    try? FileManager.default.removeItem(at: file)
                } else {
                    onComplete(file)
                }
            } catch {
                guard !Task.isCancelled else { return }
                logger.error("Video download for trimming failed: \(error.localizedDescription)")
                errorMessage = error.localizedDescription
            }
        }
    }
    
    /// Stops the download and deletes what was downloaded so far.
    func cancel() {
        download?.cancel()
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
        
        var request = URLRequest(url: source)
        if EnvironmentService.shared.hasArchiveCookie {
            request.allHTTPHeaderFields = ["Cookie": EnvironmentService.shared.archiveCookie]
        }
        
        logger.debug("Downloading for trimming: \(source.lastPathComponent)")
        let observer = ProgressObserver { [weak self] fraction in
            Task { @MainActor in self?.progress = Float(fraction) }
        }
        let (downloaded, response) = try await URLSession.shared.download(for: request, delegate: observer)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
            throw DownloadError.serverError(status)
        }
        let size = try FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? UInt64 ?? 0
        guard size > 0 else { throw DownloadError.emptyFile }
        
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("trim_\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        try FileManager.default.moveItem(at: downloaded, to: destination)
        return destination
    }
    
    private enum DownloadError: LocalizedError {
        case noVideo, noPlayableFile, emptyFile, serverError(Int)
        
        var errorDescription: String? {
            switch self {
            case .noVideo: return "No video selected for trimming"
            case .noPlayableFile: return "Could not find playable file"
            case .emptyFile: return "Downloaded file is empty"
            case .serverError(let status): return "Download failed with HTTP status: \(status)"
            }
        }
    }
    
    private final class ProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let onProgress: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?
        
        init(onProgress: @escaping @Sendable (Double) -> Void) {
            self.onProgress = onProgress
        }
        
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [onProgress] progress, _ in
                onProgress(progress.fractionCompleted)
            }
        }
    }
}
