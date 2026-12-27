import Foundation
import Testing
@testable import LATV

struct AcknowledgementsTests {
    /// The screen shows every word of the file, and licences as they were written.
    @Test
    func notice_isShownWhole() throws {
        let text = try #require(Acknowledgements.text(in: .main)), notice = Acknowledgements(text)

        #expect(notice.introduction.contains { $0.text.contains("[FFmpeg](https://ffmpeg.org)") })
        #expect(notice.sections.filter { !$0.isInner }.map(\.title) == ["FFmpeg", "Parts of FFmpeg with terms of their own", "dav1d"])
        let licence = try #require(notice.sections.first { $0.title == "GNU Lesser General Public License, version 2.1" })
        #expect(licence.isInner && licence.blocks.allSatisfy(\.isVerbatim))
        #expect(licence.blocks.first?.text == """
                              GNU LESSER GENERAL PUBLIC LICENSE
                                   Version 2.1, February 1999
            """)

        func words(_ text: String) -> [Substring] { text.split { $0.isWhitespace || $0.isNewline } }
        let shown = notice.introduction.map(\.text) + notice.sections.flatMap { [$0.title] + $0.blocks.map(\.text) }
        let written = text.components(separatedBy: "\n").filter { !$0.hasPrefix("```") && !$0.hasPrefix("# Software of others") }
            .map { $0.hasPrefix("##") ? String($0.drop { $0 == "#" }) : $0.hasPrefix("- ") ? "\u{2022}" + $0.dropFirst() : $0 }
        // "- " inside a licence stays what it is
        func plain(_ text: String) -> [String] { words(text).map(String.init).filter { $0 != "-" && $0 != "\u{2022}" } }
        #expect(plain(shown.joined(separator: "\n")) == plain(written.joined(separator: "\n")))
        #expect(Set(notice.sections.flatMap(\.blocks).map(\.id)).count == notice.sections.flatMap(\.blocks).count)
    }
}
