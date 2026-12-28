//
//  StillFrameLoader.swift
//  LostArchiveTV
//

import UIKit

/// Loads the small pictures shown until a video plays, and keeps the recent ones in memory.
@MainActor
final class StillFrameLoader {
    static let shared = StillFrameLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]

    /// Apart from the video requests, and below them in priority.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.networkServiceType = .background
        return URLSession(configuration: configuration)
    }()

    init() { cache.countLimit = 60 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func image(for url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let task = loading[url] { return await task.value }
        let task = Task { await Self.load(url) }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil && loading[url] == nil {
            Task { _ = await image(for: url) }
        }
    }

    nonisolated private static func load(_ url: URL) async -> UIImage? {
        guard let data = try? await data(from: url) else { return nil }
        return await UIImage(data: data)?.byPreparingForDisplay()
    }

    /// The file of a small picture, which is not kept.
    /// - Returns: nil when the server has none.
    /// - Throws: when asking again later can help.
    nonisolated static func data(from url: URL) async throws -> Data? {
        let (data, response) = try await session.data(from: ArchiveAddress.loadable(url))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403, 404, 410: return nil
        default: throw URLError(.badServerResponse)
        }
    }
}
