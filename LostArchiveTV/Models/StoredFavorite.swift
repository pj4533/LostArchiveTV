//
//  StoredFavorite.swift
//  LostArchiveTV
//

import Foundation

/// A favorite as it is saved. The format is shared with released versions: do not change it.
struct StoredFavorite: Codable, SalvageDecodable {
    let identifier: String
    let collection: String
    let title: String
    let description: String
    let videoURLString: String
    let startPosition: Double
    let timestamp: Date?
}
