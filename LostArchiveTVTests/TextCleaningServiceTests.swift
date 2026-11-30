//
//  TextCleaningServiceTests.swift
//  LostArchiveTVTests
//

import Testing
import Foundation
@testable import LATV

struct TextCleaningServiceTests {

    // MARK: - Tags

    @Test
    func clean_issueExample_stripsTagsAndKeepsBlockBreaks() {
        // Arrange
        let html = "<p>This is a &quot;test&quot; description with &amp; HTML tags</p><br><div style=\"color:red\">More content</div>"

        // Act
        let cleaned = TextCleaningService.clean(html)

        // Assert
        #expect(cleaned == "This is a \"test\" description with & HTML tags\nMore content")
    }

    @Test
    func clean_inlineTags_removedWithoutBreakingWords() {
        let cleaned = TextCleaningService.clean("A <b>bold</b> and <a href=\"https://archive.org\" target=\"_blank\">linked</a> word<span/>s")

        #expect(cleaned == "A bold and linked words")
    }

    @Test
    func clean_brVariants_becomeLineBreaks() {
        let cleaned = TextCleaningService.clean("one<br>two<BR/>three<br />four")

        #expect(cleaned == "one\ntwo\nthree\nfour")
    }

    @Test
    func clean_listItems_eachOnOwnLine() {
        let cleaned = TextCleaningService.clean("<ul><li>Reel 1</li><li>Reel 2</li></ul>")

        #expect(cleaned == "Reel 1\nReel 2")
    }

    @Test
    func clean_commentsScriptsAndStyles_removedWithContent() {
        let html = "Before<!-- a > b --><script>alert('x')</script><style>p { color: red }</style>After"

        let cleaned = TextCleaningService.clean(html)

        #expect(cleaned == "BeforeAfter")
    }

    @Test
    func clean_lessThanInPlainText_isKept() {
        #expect(TextCleaningService.clean("5 < 6 and 7 > 3") == "5 < 6 and 7 > 3")
        #expect(TextCleaningService.clean("Rated <3 stars") == "Rated <3 stars")
    }

    @Test
    func clean_unterminatedTag_isKeptAsText() {
        #expect(TextCleaningService.clean("Broken <b tag") == "Broken <b tag")
    }

    // MARK: - Entities

    @Test
    func clean_namedEntities_decoded() {
        let cleaned = TextCleaningService.clean("Tom &amp; Jerry &mdash; &lt;1940&gt; &copy; MGM&hellip;")

        #expect(cleaned == "Tom & Jerry \u{2014} <1940> \u{00A9} MGM\u{2026}")
    }

    @Test
    func clean_numericEntities_decoded() {
        let cleaned = TextCleaningService.clean("It&#39;s &#x2018;fine&#X2019; &#128250;")

        #expect(cleaned == "It's \u{2018}fine\u{2019} \u{1F4FA}")
    }

    @Test
    func clean_escapedMarkup_staysAsText() {
        // Entities are decoded after tags are stripped, so escaped markup is shown, not removed.
        #expect(TextCleaningService.clean("Use &lt;b&gt; for bold") == "Use <b> for bold")
        #expect(TextCleaningService.clean("&amp;lt;") == "&lt;")
    }

    @Test
    func clean_unknownOrMalformedEntities_leftAsIs() {
        let cleaned = TextCleaningService.clean("AT&T &bogus; &#xZZ; &#0; & done &amp")

        #expect(cleaned == "AT&T &bogus; &#xZZ; &#0; & done &amp")
    }

    // MARK: - Whitespace

    @Test
    func clean_whitespace_collapsedAndTrimmed() {
        let cleaned = TextCleaningService.clean("  Lots\tof    space&nbsp;&nbsp;here \n\n\n  Next   line  ")

        #expect(cleaned == "Lots of space here\nNext line")
    }

    @Test
    func clean_windowsLineEndings_normalized() {
        #expect(TextCleaningService.clean("Line one\r\nLine two\r\n") == "Line one\nLine two")
    }

    @Test
    func clean_invisibleCharacters_removed() {
        let cleaned = TextCleaningService.clean("\u{FEFF}Zero\u{200B}width\u{00AD} text\u{2060}")

        #expect(cleaned == "Zerowidth text")
    }

    // MARK: - Edge cases

    @Test
    func clean_emptyAndMarkupOnly_returnEmpty() {
        #expect(TextCleaningService.clean("") == "")
        #expect(TextCleaningService.clean("<p></p><br/>&nbsp;") == "")
    }

    @Test
    func clean_plainText_unchanged() {
        let text = "A 1950s educational film about atomic energy."

        #expect(TextCleaningService.clean(text) == text)
    }

    @Test
    func clean_nonLatinText_preserved() {
        #expect(TextCleaningService.clean("<p>日本のアニメ — café</p>") == "日本のアニメ — café")
    }

    @Test
    func clean_largeDescription_isFast() {
        // Arrange: ~60 KB of typical Archive.org markup
        let chunk = "<p>Prelinger Archives &amp; friends: <a href=\"https://archive.org/details/prelinger\">collection</a>.</p><br />"
        let html = String(repeating: chunk, count: 500)

        // Act
        let start = Date()
        let cleaned = TextCleaningService.clean(html)
        let elapsed = Date().timeIntervalSince(start)

        // Assert
        #expect(cleaned.hasPrefix("Prelinger Archives & friends: collection.\nPrelinger"))
        #expect(elapsed < 0.5)
    }

    // MARK: - Integration

    @Test
    func searchResult_description_isCleaned() {
        let result = SearchResult(
            identifier: ArchiveIdentifier(identifier: "test", collection: "test"),
            score: 1,
            metadata: ["description": "<p>Hello &amp; welcome</p>"]
        )

        #expect(result.description == "Hello & welcome")
    }
}
