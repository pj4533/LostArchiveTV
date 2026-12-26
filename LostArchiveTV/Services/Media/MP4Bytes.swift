//
//  MP4Bytes.swift
//  LostArchiveTV
//

import Foundation

/// Big-endian numbers in a piece of a file. Every read is checked, because the positions come from the file itself.
struct MP4Bytes {
    let data: Data
    var count: Int { data.count }

    init(_ data: Data) { self.data = data }

    private func number(_ at: Int, _ width: Int) throws -> UInt64 {
        guard at >= 0, width <= data.count, at <= data.count - width else { throw MP4Error.damaged("a box is too short") }
        return data.withUnsafeBytes { raw in
            var value: UInt64 = 0
            for index in at..<at + width { value = value << 8 | UInt64(raw[index]) }
            return value
        }
    }

    func u8(_ at: Int) throws -> Int { Int(try number(at, 1)) }
    func u16(_ at: Int) throws -> Int { Int(try number(at, 2)) }
    func u32(_ at: Int) throws -> Int { Int(try number(at, 4)) }
    func i32(_ at: Int) throws -> Int { Int(Int32(truncatingIfNeeded: try number(at, 4))) }
    func i64(_ at: Int) throws -> Int64 { Int64(bitPattern: try number(at, 8)) }

    /// A 64 bit number without a sign. No size, time or position in a film needs the highest bit.
    func u64(_ at: Int) throws -> Int64 {
        guard let value = Int64(exactly: try number(at, 8)) else { throw MP4Error.damaged("a number is out of range") }
        return value
    }

    /// Four letters that name a box or a codec.
    func tag(_ at: Int) throws -> String {
        let value = try number(at, 4)
        return String(String.UnicodeScalarView((0..<4).map { Unicode.Scalar(UInt8(truncatingIfNeeded: value >> (24 - 8 * $0))) }))
    }

    func part(_ range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= data.count else { throw MP4Error.damaged("a box is too short") }
        return data.subdata(in: data.startIndex + range.lowerBound..<data.startIndex + range.upperBound)
    }

    /// The whole piece as 32 bit numbers.
    static func words(_ data: Data) -> [UInt32] {
        data.withUnsafeBytes { raw in
            (0..<raw.count / 4).map { UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
    }
}

/// Arithmetic with numbers from a file. Where the sum of a sound film fits easily, a made-up one must not end the app.
enum Checked {
    static func sum(_ a: Int64, _ b: Int64) throws -> Int64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        guard !overflow else { throw MP4Error.damaged("a number is out of range") }
        return value
    }

    static func product(_ a: Int64, _ b: Int64) throws -> Int64 {
        let (value, overflow) = a.multipliedReportingOverflow(by: b)
        guard !overflow else { throw MP4Error.damaged("a number is out of range") }
        return value
    }

    /// A time that others can add to and subtract from without looking.
    static func time(_ value: Int64) throws -> Int64 {
        guard value.magnitude <= 1 << 60 else { throw MP4Error.damaged("a time is out of range") }
        return value
    }

    /// The nearest whole number, for a time or a length that was worked out. In the same limits as `time(_:)`.
    static func whole(_ value: Double) throws -> Int64 {
        guard value.magnitude <= Double(1 << 60) else { throw MP4Error.damaged("a time is out of range") }    // also when it is no number
        return Int64(value.rounded())
    }

    /// `value * scale / unit`, rounded down, for a value that is not negative.
    static func scaled(_ value: Int64, by scale: Int64, over unit: Int64) throws -> Int64 {
        guard value >= 0, scale >= 0, unit > 0 else { throw MP4Error.damaged("a time is out of range") }
        let wide = UInt64(value).multipliedFullWidth(by: UInt64(scale))
        guard wide.high < UInt64(unit), let result = Int64(exactly: UInt64(unit).dividingFullWidth(wide).quotient) else {
            throw MP4Error.damaged("a time is out of range")
        }
        return result
    }

    /// `value * scale / unit` for an estimate, within `0...most`.
    static func estimate(_ value: Int, _ scale: Int, _ unit: Int, most: Int) -> Int {
        let guess = Double(value) * Double(scale) / Double(max(1, unit))
        return guess >= Double(most) ? most : max(0, Int(guess))
    }
}

extension Array where Element: Comparable {
    /// How many elements of a sorted array are smaller than the value: the place of the first that is not.
    func countBelow(_ value: Element) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// How many elements of a sorted array are not larger than the value.
    func countUpTo(_ value: Element) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle] <= value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
