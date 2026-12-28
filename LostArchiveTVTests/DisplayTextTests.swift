//
//  DisplayTextTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// Issue #7: descriptions used to show their HTML.
@MainActor
struct DisplayTextTests {
    @Test(arguments: [
        (#"<p>This is a &quot;test&quot; description with &amp; HTML tags</p><br><div style="color:red">More content</div>"#,
         "This is a \"test\" description with & HTML tags\nMore content"),
        // Real items: YourFriendTheForest and case_of_the_prize_winning_plants
        ("the importance of preventing forest fires.<p>\nThis film can be purchased on DVD</p>",
         "the importance of preventing forest fires.\nThis film can be purchased on DVD"),
        (#"contact <a href="mailto:footage@avgeeks.com" rel="ugc nofollow">A/V Geeks LLC</a>."#, "contact A/V Geeks LLC."),
        ("<ul><li>One</li><li>Two</li></ul>", "• One\n• Two"),
        ("&lt;div&gt;Escaped once more&lt;/div&gt; &amp;amp; done", "Escaped once more\n& done"),
        ("A<!-- hidden --><style>p { color: red }</style><SCRIPT>if (a < b) {}</SCRIPT>B", "AB"),
        ("caf&eacute; &#39;x&#39; &#x2014; &hellip;&nbsp;&nbsp;end", "café 'x' — … end"),
        ("  a \t b\r\n\r\n\r\nc\u{200B}d \n", "a b\ncd"),
        ("", ""), ("   ", ""), ("<br/><br />", ""),
    ])
    func html_becomesPlainText(raw: String, expected: String) {
        #expect(DisplayText.clean(raw) == expected)
    }

    @Test(arguments: ["2 < 3 and 5 > 4", "I <3 trains", "Write to <me@example.com>", "AT&T & co; &unknown;", "[COSCUP 2008] Talk",
                      "['unfinished", "👨‍👩‍👧 family", "&#0; &#xFFFFFFFF;"])
    func textThatOnlyLooksLikeHTML_isLeftAlone(raw: String) {
        #expect(DisplayText.clean(raw) == raw)
    }

    @Test(arguments: [("Good <a href=\"http://x", "Good"), ("Good <b", "Good"), ("Good <a href=\"x>text</a>", "Good text"),
                      ("Good <!-- never closed", "Good")])
    func brokenHTML_losesOnlyTheBrokenTag(raw: String, expected: String) {
        #expect(DisplayText.clean(raw) == expected)
    }

    /// Issue #165: about 0.9 % of the descriptions in the search index are lists stored as text.
    @Test
    func listStoredAsText_isShownAsLines() {
        #expect(DisplayText.clean(#"['Title from data sheet', "It's a film", 'Don\'t <b>miss</b> it']"#)
                == "Title from data sheet\nIt's a film\nDon't miss it")
    }

    @Test
    func title_staysOnOneLine() {
        #expect(DisplayText.title("One<br>Two\nThree") == "One Two Three")
    }

    /// Such a title left an empty line where the name of the video should be.
    @Test(arguments: ["", "  ", "<Video>", "<br/>"])
    func titleWithoutText_isTheIdentifier(raw: String) throws {
        let result = SearchResult(identifier: ArchiveIdentifier(identifier: "item", collection: "test"), score: 1, metadata: ["title": raw])
        #expect(result.title == "item")
        let url = try #require(URL(string: "https://archive.org/download/item/item.mp4"))
        let video = CachedVideo(identifier: "item", collection: "test",
                                metadata: ArchiveMetadata(files: [], metadata: ItemMetadata(identifier: "item", title: raw, description: nil)),
                                mp4File: ArchiveFile(name: "item.mp4", format: "h.264", size: nil, length: nil), videoURL: url,
                                asset: AVURLAsset(url: url), startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
        #expect(video.title == "item")
    }

    @Test
    func longDescription_isQuick() {
        let raw = String(repeating: #"<p>Some &amp; text with <a href="https://archive.org">a link</a></p>"#, count: 5_000)
        let start = Date()
        let text = DisplayText.make(raw)
        #expect(text.hasPrefix("Some & text with a link\nSome"))
        #expect(Date().timeIntervalSince(start) < 0.1, "the main thread may ask for this")
    }

    @Test
    func everyModel_showsCleanText_butFavoritesKeepTheOriginal() throws {
        let raw = "A &amp; B", description = "<div>About it</div>"
        let result = SearchResult(identifier: ArchiveIdentifier(identifier: "i", collection: "c"), score: 1,
                                  metadata: ["title": raw, "description": description])
        #expect(result.title == "A & B" && result.description == "About it")

        let test = CachedVideo.test("i")
        let video = CachedVideo(identifier: "i", collection: "c",
                                metadata: ArchiveMetadata(files: [], metadata: ItemMetadata(identifier: "i", title: raw, description: description)),
                                mp4File: test.mp4File, videoURL: test.videoURL, asset: test.asset, startPosition: 0,
                                addedToFavoritesAt: nil, totalFiles: 1)
        #expect(video.title == "A & B" && video.description == "About it")

        let storage = try TestDefaults()
        FavoritesManager(defaults: storage.defaults).addFavorite(video)
        let loaded = try #require(FavoritesManager(defaults: storage.defaults).favorites.first)
        #expect(loaded.metadata.metadata?.description == description && loaded.description == "About it")
        #expect(loaded.metadata.metadata?.title == raw && loaded.title == "A & B")
    }
}
