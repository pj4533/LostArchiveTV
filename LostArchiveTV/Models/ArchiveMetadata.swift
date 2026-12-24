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
}
