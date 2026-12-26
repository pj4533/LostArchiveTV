//
//  SampleEntry+Silence.swift
//  LostArchiveTV
//

import Foundation

/// AVPlayer stops at a fragment that has pictures and no sound, or takes it for the end, when the film has sound elsewhere. Many films
/// have pictures for longer than sound. So where the sound is missing, there has to be silence in the same codec.
extension SampleEntry {
    /// One packet of silence that takes the place of a packet of this sound. Nil for codecs whose silence is not known here.
    func silence(like packet: Data) -> Data? {
        switch format {
        case "mp4a.40.2": aacChannels.flatMap(Self.silentAAC)
        case ".mp3": Self.silentMP3(like: packet)
        case "sowt", "twos": Data(count: packet.count)
        case "ulaw": Data(repeating: 0xFF, count: packet.count)
        case "alaw": Data(repeating: 0xD5, count: packet.count)
        default: nil
        }
    }

    /// The header says how long the frame is. Everything after it is zero: no part of the frame has any data.
    private static func silentMP3(like packet: Data) -> Data? {
        guard packet.count > 40 else { return nil }
        var frame = [UInt8](packet.prefix(4)) + [UInt8](repeating: 0, count: packet.count - 4)
        // Zeros have no valid checksum, so there is none
        frame[1] |= 1
        return Data(frame)
    }

    /// A frame whose channels have no spectrum, see ISO 14496-3, table 4.3.
    private static func silentAAC(channels: Int) -> Data? {
        // Kinds of elements: 0 one channel, 1 two channels, 3 the one for low tones. Apple does not decode
        // the arrangement with the number 4
        let layouts = [1: [0], 2: [1], 3: [0, 1], 5: [0, 1, 1], 6: [0, 1, 1, 3], 7: [0, 1, 1, 1, 3]]
        guard let layout = layouts[channels] else { return nil }
        var bits: [UInt8] = [], count = [0: 0, 1: 0, 3: 0]
        func add(_ value: Int, _ length: Int) { bits += (0..<length).reversed().map { UInt8(value >> $0 & 1) } }
        for kind in layout {
            add(kind, 3)
            add(count[kind, default: 0], 4)
            count[kind, default: 0] += 1
            if kind == 1 { add(0, 1) }
            // Gain 8, then one long window: 1 + 2 + 1, no bands 6, no prediction 1, and none of the three tools
            for _ in 0..<(kind == 1 ? 2 : 1) { add(0, 8 + 4 + 6 + 1 + 3) }
        }
        add(7, 3)
        bits += [UInt8](repeating: 0, count: (8 - bits.count % 8) % 8)
        return Data(stride(from: 0, to: bits.count, by: 8).map { bits[$0..<$0 + 8].reduce(0) { $0 << 1 | $1 } })
    }
}
