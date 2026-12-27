//
//  FreeSpace.swift
//  LostArchiveTV
//

import Foundation

/// The room left on the device. Reading it needs a declared reason, see `PrivacyInfo.xcprivacy` (E174.1).
enum FreeSpace {
    /// Nil when the system does not say.
    static func bytes(at folder: URL) -> Int64? {
        // A new value for every question: a URL keeps the first answer
        var folder = folder
        folder.removeAllCachedResourceValues()
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
