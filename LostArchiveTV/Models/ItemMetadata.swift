//
//  ItemMetadata.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation

struct ItemMetadata: Codable {
    let identifier: String?
    let title: String?
    let description: String?
}

extension ItemMetadata {
    /// Archive.org returns a list instead of a string when an uploader entered a field more than once.
    /// Accept both, so that a repeated description does not make the whole item unplayable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            if let value = try? container.decode(String.self, forKey: key) { return value }
            return (try? container.decode([String].self, forKey: key))?.joined(separator: "\n")
        }
        self.init(identifier: text(.identifier), title: text(.title), description: text(.description))
    }
}
