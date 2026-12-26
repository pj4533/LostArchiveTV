//
//  BlockMemory.swift
//  LostArchiveTV
//

import Foundation

/// The blocks that the store keeps in memory, at most `limit` bytes. The ones not used for longest go first.
struct BlockMemory {
    private struct Block {
        let data: Data
        var lastUse: Int
    }

    private(set) var limit: Int
    private(set) var bytes = 0
    private var files: [String: [Int: Block]] = [:]
    private var uses = 0

    init(limit: Int) { self.limit = limit }

    func contains(_ index: Int, of key: String) -> Bool { files[key]?[index] != nil }

    func bytes(of key: String) -> Int { files[key]?.values.reduce(0) { $0 + $1.data.count } ?? 0 }

    mutating func block(_ index: Int, of key: String) -> Data? {
        guard let data = files[key]?[index]?.data else { return nil }
        uses += 1
        files[key]?[index]?.lastUse = uses
        return data
    }

    /// - Parameter beside: bytes of unfinished blocks, which count towards the limit too.
    mutating func insert(_ data: Data, _ index: Int, of key: String, beside: Int = 0) {
        uses += 1
        bytes += data.count - (files[key]?[index]?.data.count ?? 0)
        files[key, default: [:]][index] = Block(data: data, lastUse: uses)
        shrink(beside)
    }

    mutating func setLimit(_ limit: Int, beside: Int = 0) {
        self.limit = limit
        shrink(beside)
    }

    /// Makes room for unfinished blocks that have grown.
    mutating func shrink(_ beside: Int) {
        while bytes + beside > limit, let oldest = oldest() { remove(oldest.index, of: oldest.key) }
    }

    mutating func removeAll(of key: String) {
        bytes -= bytes(of: key)
        files[key] = nil
    }

    mutating func removeAll() {
        files = [:]
        bytes = 0
    }

    private mutating func remove(_ index: Int, of key: String) {
        bytes -= files[key]?.removeValue(forKey: index)?.data.count ?? 0
        if files[key]?.isEmpty == true { files[key] = nil }
    }

    /// A walk over all blocks. There are fewer than 200.
    private func oldest() -> (key: String, index: Int)? {
        var found: (key: String, index: Int, use: Int)?
        for (key, blocks) in files {
            for (index, block) in blocks where block.lastUse < found?.use ?? .max { found = (key, index, block.lastUse) }
        }
        return found.map { ($0.key, $0.index) }
    }
}
