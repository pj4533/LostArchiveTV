//
//  AVCPictureOrder.swift
//  LostArchiveTV
//

import Foundation

/// Reads from the first bytes of H.264 pictures in which order they are shown. That replaces the table that says so (`ctts`),
/// which can be 5 MB long and only be read from one of its ends. The pictures are loaded anyway.
struct AVCPictureOrder: Sendable {
    struct Picture: Equatable, Sendable {
        let isIDR: Bool
        let isReference: Bool
        /// The lower bits of the picture's place in the order. Nil when pictures are shown as they come.
        let count: Int?
    }

    private let lengthBytes: Int
    private let frameNumberBits: Int
    private let countBits: Int
    private let isInOrder: Bool
    private let hasPlanes: Bool
    private let framesOnly: Bool

    /// - Parameter descriptions: the box `stsd` of the track.
    init(descriptions: Data) throws {
        let list = MP4Bytes(descriptions)
        guard try list.u32(12) == 1, try list.tag(20) == "avc1" else { throw ShortcutRefusal("not one kind of H.264") }
        let config = try Self.configuration(in: try list.part(16..<min(descriptions.count, 16 + list.u32(16))))
        lengthBytes = (try config.u8(4) & 3) + 1
        guard try config.u8(5) & 31 == 1 else { throw ShortcutRefusal("not one parameter set") }
        let length = try config.u16(6)
        guard let set = AVCSequence(try config.part(8..<max(8, 8 + length))) else { throw ShortcutRefusal("a parameter set that makes no sense") }
        guard set.orderType == 0 || set.orderType == 2 else { throw ShortcutRefusal("picture order of type \(set.orderType)") }
        frameNumberBits = set.frameNumberBits
        isInOrder = set.orderType == 2
        countBits = set.countBits
        framesOnly = set.framesOnly
        hasPlanes = set.hasPlanes
    }

    /// The box `avcC` in the description of the pictures.
    private static func configuration(in entry: Data) throws -> MP4Bytes {
        let bytes = MP4Bytes(entry)
        var at = 86
        while at + 8 <= entry.count {
            let length = try bytes.u32(at)
            guard length >= 8, length <= entry.count - at else { break }
            if try bytes.tag(at + 4) == "avcC" { return MP4Bytes(try bytes.part(at + 8..<at + length)) }
            at += length
        }
        throw ShortcutRefusal("no parameter set")
    }

    /// What the first slice of a sample says.
    func picture(in sample: Data) throws -> Picture {
        let bytes = MP4Bytes(sample)
        var at = 0
        while at + lengthBytes < sample.count {
            var length = 0
            for index in 0..<lengthBytes { length = length << 8 | (try bytes.u8(at + index)) }
            let header = try bytes.u8(at + lengthBytes), type = header & 31
            guard type == 1 || type == 5 else {
                at += lengthBytes + length
                continue
            }
            let start = at + lengthBytes + 1
            // A slice that begins with fewer bytes than this is padded: what is read of it lies in front.
            var bits = BitReader(try bytes.part(start..<min(sample.count, start + 40)))
            for _ in 0..<3 { _ = bits.exp() }
            if hasPlanes { bits.skip(2) }
            bits.skip(frameNumberBits)
            if !framesOnly, bits.flag() { bits.skip(1) }
            if type == 5 { _ = bits.exp() }
            let count = isInOrder ? nil : bits.number(countBits)
            guard !bits.isOver else { throw ShortcutRefusal("a header that ends too early") }
            return Picture(isIDR: type == 5, isReference: header >> 5 & 3 != 0, count: count)
        }
        throw ShortcutRefusal("a sample without a picture")
    }

    /// The place of every picture in the order of showing, for pictures that begin with a keyframe and end before one.
    /// Refuses unless the counts of the pictures leave no gap: then one is missing, or the pictures do not follow each other evenly.
    func ranks(of pictures: [Picture]) throws -> [Int] {
        if isInOrder { return Array(pictures.indices) }
        var ranks = Array(repeating: 0, count: pictures.count), first = 0, step: Int?
        while first < pictures.count {
            // Counting begins again at each picture of this kind, and nothing after it is shown before it.
            let last = pictures[(first + 1)...].firstIndex { $0.isIDR } ?? pictures.count
            let order = try counts(of: pictures[first..<last]).enumerated().sorted { $0.element < $1.element }
            for (one, next) in zip(order, order.dropFirst()) {
                let distance = next.element - one.element
                guard distance > 0, distance == step ?? distance else { throw ShortcutRefusal("the counts of the pictures have gaps") }
                step = distance
            }
            for (rank, picture) in order.enumerated() { ranks[first + picture.offset] = first + rank }
            first = last
        }
        return ranks
    }

    /// The whole counts, of which the pictures only hold the lower bits (H.264, 8.2.1.1).
    private func counts(of pictures: ArraySlice<Picture>) throws -> [Int] {
        let range = 1 << countBits
        var low = 0, high = 0
        return try pictures.enumerated().map { index, picture in
            guard let count = picture.count else { throw ShortcutRefusal("a picture without a count") }
            if index == 0, !picture.isIDR { low = count }
            var top = high
            if count < low, low - count >= range / 2 { top += range } else if count > low, count - low > range / 2 { top -= range }
            if picture.isReference { (low, high) = (count, top) }
            return top + count
        }
    }
}
