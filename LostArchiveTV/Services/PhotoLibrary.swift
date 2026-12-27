//
//  PhotoLibrary.swift
//  LostArchiveTV
//

import Foundation
import Photos

/// The app only ever adds videos to the photo library, so this asks for no more than that.
enum PhotoLibrary {
    enum AccessError: LocalizedError {
        case denied
        var errorDescription: String? { "Permission to save to Photos is required. Please allow in Settings." }
    }
    
    /// Asks the user the first time. Someone who allowed full access before is not asked again.
    static func requestAddAccess() async -> Bool {
        await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized
    }
    
    static func addVideo(at url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
