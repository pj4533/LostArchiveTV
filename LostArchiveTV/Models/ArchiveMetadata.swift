//
//  ArchiveMetadata.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation

struct ArchiveMetadata: Codable {
    let files: [ArchiveFile]
    let metadata: ItemMetadata?
    /// Host that holds the item right now, such as `ia800300.us.archive.org`. Items move, so never store it.
    var server: String? = nil
    /// Folder of the item on `server`, such as `/12/items/GasolineAge`.
    var dir: String? = nil
    /// Other servers that hold a full copy of the item. Never store them either.
    var alternates: AlternateLocations? = nil

    enum CodingKeys: String, CodingKey {
        case files, metadata, server, dir
        case alternates = "alternate_locations"
    }

    struct Location: Codable, Equatable {
        let server: String
        let dir: String
    }

    struct AlternateLocations: Codable {
        let workable: [Location]
    }
}

extension ArchiveMetadata.AlternateLocations {
    /// Only an extra: an answer in an unexpected form must not make the item unplayable.
    init(from decoder: Decoder) {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        workable = (try? container?.decode([ArchiveMetadata.Location].self, forKey: .workable)) ?? []
    }
}
