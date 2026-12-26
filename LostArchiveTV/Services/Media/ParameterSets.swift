//
//  ParameterSets.swift
//  LostArchiveTV
//

import Foundation

/// H.264 and HEVC decoders need a few small sets of parameters before the first picture. They belong into the header of a film. In
/// films marked `avc3` or `hev1` they can lie in front of the pictures only.
enum ParameterSets {
    static func hasAVC(_ config: MP4Bytes) throws -> Bool { try config.count > 6 && config.u8(5) & 31 > 0 }

    static func hasHEVC(_ config: MP4Bytes) throws -> Bool {
        guard config.count > 23 else { return false }
        var place = 23, found: Set<Int> = []
        for _ in 0..<(try config.u8(22)) {
            let type = try config.u8(place) & 63, count = try config.u16(place + 1)
            place += 3
            for _ in 0..<count { place += 2 + (try config.u16(place)) }
            if count > 0 { found.insert(type) }
        }
        return found.isSuperset(of: [32, 33, 34])
    }

    static func completeAVC(_ config: MP4Bytes, from picture: Data) throws -> Data {
        let units = try units(of: picture, lengthBytes: (try config.u8(4) & 3) + 1)
        let sequence = units.filter { ($0.first ?? 0) & 31 == 7 }, pictures = units.filter { ($0.first ?? 0) & 31 == 8 }
        guard let first = sequence.first, first.count > 3, !pictures.isEmpty else { throw MP4Error.damaged("no parameter sets before the first picture") }
        // Profile and level stand in front of the first set as well
        let profile = first.subdata(in: first.startIndex + 1..<first.startIndex + 4)
        return Data([1]) + profile + Data([0xFC | UInt8(try config.u8(4) & 3), 0xE0 | UInt8(min(31, sequence.count))])
            + joined(sequence.prefix(31)) + Data([UInt8(min(255, pictures.count))]) + joined(pictures.prefix(255))
    }

    static func completeHEVC(_ config: MP4Bytes, from picture: Data) throws -> Data {
        let units = try units(of: picture, lengthBytes: (try config.u8(21) & 3) + 1)
        var arrays = Data()
        for type in [32, 33, 34] {
            let sets = units.filter { Int($0.first ?? 0) >> 1 & 63 == type }
            guard !sets.isEmpty else { throw MP4Error.damaged("no parameter sets before the first picture") }
            arrays += Data([0x80 | UInt8(type)]) + MP4Build.number(sets.count, 2) + joined(sets[...])
        }
        return try config.part(0..<22) + Data([3]) + arrays
    }

    private static func joined(_ sets: ArraySlice<Data>) -> Data { sets.reduce(Data()) { $0 + MP4Build.number($1.count, 2) + $1 } }

    /// The units in front of the first slice of a picture.
    private static func units(of picture: Data, lengthBytes: Int) throws -> [Data] {
        let bytes = MP4Bytes(picture)
        var found: [Data] = [], place = 0
        while place < bytes.count, found.count < 64 {
            var length = 0
            for index in 0..<lengthBytes { length = length << 8 | (try bytes.u8(place + index)) }
            place += lengthBytes
            // Parameter sets are short. Everything longer is a picture.
            if length <= 4096 { found.append(try bytes.part(place..<place + length)) }
            place += length
        }
        return found
    }
}
