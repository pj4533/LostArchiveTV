import Foundation

struct FeedPreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var enabledCollections: [String]
    var savedIdentifiers: [UserSelectedIdentifier]
    var isSelected: Bool
    
    init(id: String = UUID().uuidString, 
         name: String, 
         enabledCollections: [String],
         savedIdentifiers: [UserSelectedIdentifier] = [],
         isSelected: Bool = false) {
        self.id = id
        self.name = name
        self.enabledCollections = enabledCollections
        self.savedIdentifiers = savedIdentifiers
        self.isSelected = isSelected
    }
    
    static func == (lhs: FeedPreset, rhs: FeedPreset) -> Bool {
        return lhs.id == rhs.id
    }
    
    // Create a preset from current settings
    static func fromCurrentSettings(
        name: String, 
        enabledCollections: [String],
        savedIdentifiers: [UserSelectedIdentifier]
    ) -> FeedPreset {
        return FeedPreset(
            name: name,
            enabledCollections: enabledCollections,
            savedIdentifiers: savedIdentifiers,
            isSelected: true
        )
    }
}

extension FeedPreset: SalvageDecodable {
    /// Keeps the preset and its readable identifiers when only some of the identifiers are damaged
    init(salvagingFrom decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let identifiers = try container.decode([SavedList.Salvaged<UserSelectedIdentifier>].self, forKey: .savedIdentifiers)
        
        self.init(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            enabledCollections: try container.decode([String].self, forKey: .enabledCollections),
            savedIdentifiers: identifiers.compactMap(\.value),
            isSelected: try container.decode(Bool.self, forKey: .isSelected)
        )
    }
}
