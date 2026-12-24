//
//  TrimmedVideoFile.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// The files that clips are exported to. They are only needed until the clip is in the photo library.
enum TrimmedVideoFile {
    private static let prefix = "trimmed_"
    private static let fileExtension = "mp4"
    
    /// A new name in the temporary directory. Photos shows it as the name of the clip.
    static func makeURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let name = "\(formatter.string(from: Date()))_\(UUID().uuidString.prefix(8))" // two exports can share a second
        return FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + name)
            .appendingPathExtension(fileExtension)
    }
    
    /// Deletes clips that were never cleaned up. Versions up to 1.1 left every one in the documents directory.
    ///
    /// Call this only at launch, when nothing is being exported.
    static func removeLeftovers(in directories: [URL] = [.documentsDirectory, .temporaryDirectory]) {
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey]
            )) ?? []
            
            for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == fileExtension {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    Logger.files.error("Could not delete \(file.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }
}
