import Foundation

struct SearchResult: Identifiable, Equatable {
    let id = UUID()
    let identifier: ArchiveIdentifier
    let score: Float
    let metadata: [String: String]
    var fileCount: Int?
    
    // Computed properties for UI display
    var title: String { metadata["title"].map(DisplayText.title) ?? identifier.identifier }
    var description: String { metadata["description"].map(DisplayText.clean) ?? "" }
    var year: Int? { 
        guard let yearStr = metadata["year"], let year = Int(yearStr) else { return nil }
        return year
    }
    var collections: [String] {
        guard let collectionsStr = metadata["collection"] else { return [identifier.collection] }
        return collectionsStr.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    
    // Equatable implementation
    static func == (lhs: SearchResult, rhs: SearchResult) -> Bool {
        return lhs.identifier == rhs.identifier &&
               lhs.score == rhs.score &&
               lhs.metadata == rhs.metadata &&
               lhs.fileCount == rhs.fileCount
    }
}

struct SearchFilter: Equatable {
    var startYear: Int? = nil
    var endYear: Int? = nil
    /// More than a fifth of the videos have no year. A year filter hides them unless this is set.
    var includesUndated = false
    
    /// False when the filter lets everything through
    var isActive: Bool { startYear != nil || endYear != nil }
    
    /// The active year range in words, or nil without one
    var yearsDescription: String? {
        switch (startYear, endYear) {
        case (nil, nil): return nil
        case (let start?, nil): return "From \(start)"
        case (nil, let end?): return "Up to \(end)"
        case (let start?, let end?): return start == end ? "\(start)" : "\(start) to \(end)"
        }
    }
    
    // Convert filter to Pinecone query format
    func toPineconeFilter(excludedCollections: [String] = []) -> [String: Any]? {
        var filterComponents: [[String: Any]] = []
        
        if !excludedCollections.isEmpty {
            filterComponents.append(["collection": ["$nin": excludedCollections]])
        }
        
        if isActive {
            var range: [String: Int] = [:]
            range["$gte"] = startYear
            range["$lte"] = endYear
            let isInRange = ["year": range]
            filterComponents.append(includesUndated ? ["$or": [isInRange, ["year": ["$exists": false]]]] : isInRange)
        }
        
        // Combine filters with $and operator
        return filterComponents.isEmpty ? nil : ["$and": filterComponents]
    }
}
