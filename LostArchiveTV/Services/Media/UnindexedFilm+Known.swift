//
//  UnindexedFilm+Known.swift
//  LostArchiveTV
//

import Foundation

extension UnindexedFilm.Settings {
    /// The films of the collection `PeriscopeFilm`, with a time code in the picture. Taken from 45 whole ones, looked at in December
    /// 2026. All of them with this layout have 23.976 pictures per second if they have sound, and 18 if they have none.
    static let periscope = [
        Self("High, 960x540", picture: "68eae3f2c0", sequence: "67640029acd940f0117ee100000303e90000bb800f183196",
             silent: "67640029acd940f0117ee1000003000100000300240f183196"),
        Self("Main, 960x540", picture: "68ebe3cb20", sequence: "674d4028eca07808bf70800001f480005dc0078c18cb",
             silent: "674d4028eca07808bf70800000030080000012078c18cb"),
        Self("High, 950x540", picture: "68ebe3cb22c0", sequence: "67640029acd940f01179ae1000003e90000bb800f1831960",
             silent: "67640029acd940f01179ae1000000300100000030240f1831960"),
    ]

    private init(_ name: String, picture: String, sequence: String, silent: String) {
        self.init(name: name, picture: Self.bytes(picture), sequence: Self.bytes(sequence), silentSequence: Self.bytes(silent), rate: 24000.0 / 1001,
                  silentRate: 18)
    }

    private static func bytes(_ hex: String) -> Data {
        var data = Data(), rest = hex[...]
        while let byte = UInt8(rest.prefix(2), radix: 16), !rest.isEmpty {
            data.append(byte)
            rest = rest.dropFirst(2)
        }
        return data
    }
}
