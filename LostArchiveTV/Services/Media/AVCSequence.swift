//
//  AVCSequence.swift
//  LostArchiveTV
//

import Foundation

/// A sequence parameter set of H.264 (7.3.2.1.1): what holds for all pictures that follow it.
struct AVCSequence: Sendable {
    let profile: Int
    /// 1 for 4:2:0, 2 for 4:2:2, 3 for 4:4:4.
    var chroma = 1
    var depth = 8
    /// The three planes of 4:4:4 are coded apart.
    var hasPlanes = false
    var isLossless = false
    let frameNumberBits: Int
    /// How a picture says when it is shown: 0 with a count, 2 not at all, because they are shown as they come.
    let orderType: Int
    var countBits = 0
    let width: Int
    let height: Int
    /// No picture consists of two fields.
    let framesOnly: Bool

    /// - Parameter set: with the byte that names it. Nil when it ends too early or makes no sense.
    init?(_ set: Data) {
        var bits = BitReader(set.dropFirst())
        profile = bits.number(8)
        bits.skip(16)
        _ = bits.exp()
        if [44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244].contains(profile) {
            chroma = bits.exp()
            if chroma == 3 { hasPlanes = bits.flag() }
            depth = bits.exp() + 8
            _ = bits.exp()
            isLossless = bits.flag()
            if bits.flag() {
                for list in 0..<(chroma == 3 ? 12 : 8) where bits.flag() { bits.skipScaling(list < 6 ? 16 : 64) }
            }
        }
        frameNumberBits = bits.exp() + 4
        orderType = bits.exp()
        switch orderType {
        case 0: countBits = bits.exp() + 4
        case 1:
            bits.skip(1)
            _ = bits.exp()
            _ = bits.exp()
            for _ in 0..<min(255, bits.exp()) { _ = bits.exp() }
        default: break
        }
        _ = bits.exp()
        bits.skip(1)
        width = (bits.exp() + 1) * 16
        let rows = (bits.exp() + 1) * 16
        framesOnly = bits.flag()
        height = framesOnly ? rows : rows * 2
        guard !bits.isOver, frameNumberBits <= 16, countBits <= 16 else { return nil }
    }
}

/// Reads single bits, and the numbers of variable length in H.264. Behind the end everything is zero, and `isOver` tells.
struct BitReader {
    private var bytes: [UInt8] = []
    private var place = 0
    private(set) var isOver = false

    init(_ data: Data) {
        var zeros = 0
        // Without the bytes that only keep a start code from appearing
        for byte in data.prefix(1024) {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            bytes.append(byte)
        }
    }

    mutating func flag() -> Bool {
        guard place < bytes.count * 8 else {
            isOver = true
            return false
        }
        defer { place += 1 }
        return bytes[place / 8] >> (7 - UInt8(place % 8)) & 1 == 1
    }

    mutating func number(_ count: Int) -> Int { (0..<count).reduce(0) { value, _ in value << 1 | (flag() ? 1 : 0) } }

    mutating func skip(_ count: Int) { _ = number(count) }

    mutating func exp() -> Int {
        var zeros = 0
        while !flag() {
            zeros += 1
            // No number in these headers is that long
            guard zeros <= 32, !isOver else {
                isOver = true
                return 0
            }
        }
        return (1 << zeros) - 1 + number(zeros)
    }

    mutating func skipScaling(_ count: Int) {
        var last = 8, next = 8
        for _ in 0..<count {
            if next != 0 {
                let value = exp()
                next = (last + (value % 2 == 1 ? (value + 1) / 2 : -(value / 2))) & 255
            }
            if next != 0 { last = next }
        }
    }
}
