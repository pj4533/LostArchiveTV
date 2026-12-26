//
//  FixedFeedTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// The list of generated videos that `scripts/swipetest.py run --fixed` measures with.
struct FixedFeedTests {
    private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    @Test
    func onlyAServerOnThisMac_isAccepted() {
        #expect(FixedFeed(arguments: ["LATV", "-FixedFeed", "http://127.0.0.1:81"])?.server.absoluteString == "http://127.0.0.1:81")
        #expect(FixedFeed(arguments: ["LATV", "-FixedFeed", "http://example.com"]) == nil)
        #expect(FixedFeed(arguments: ["LATV", "-FixedFeed"]) == nil && FixedFeed(arguments: ["LATV"]) == nil)
        #expect(FixedFeed.active == nil, "without the argument every address stays what it is")
    }

    @Test
    func archiveAddresses_leadToTheServer_andOthersStay() throws {
        // Arrange
        let feed = FixedFeed(server: try url("http://127.0.0.1:81"))
        let address = try #require(ArchiveAddress.download(identifier: "a", file: "part 1#.mp4"))

        // Act and assert
        #expect(feed.local(address).absoluteString == "http://127.0.0.1:81/archive.org/download/a/part%201%23.mp4")
        #expect(feed.local(try url("https://dn1.us.archive.org/1/items/a/b.mp4")).absoluteString == "http://127.0.0.1:81/dn1.us.archive.org/1/items/a/b.mp4")
        #expect(feed.local(try url("https://example.com/a")).absoluteString == "https://example.com/a")
        #expect(ArchiveAddress.headers(for: feed.local(address), cookie: "secret").isEmpty, "the login cookie never goes there")
        #expect(ArchiveAddress.loadable(address) == address)
    }

    /// The byte store counts connections and trouble by host and port.
    @Test
    func hostsWithAPortOfTheirOwn_areAskedThere() throws {
        // Arrange
        let hosts = "dn1.us.archive.org=82,dn2.ca.archive.org=83,nonsense,dn3.us.archive.org=no,dn4.us.archive.org=70000"
        let feed = try #require(FixedFeed(arguments: ["LATV", "-FixedFeed", "http://127.0.0.1:81", "-FixedHosts", hosts]))

        // Act
        let asked = try ["dn1.us", "dn2.ca", "dn3.us", "dn4.us"].map { feed.local(try url("https://\($0).archive.org/a%20b.mp4")).absoluteString }

        // Assert
        #expect(asked == ["http://127.0.0.1:82/dn1.us.archive.org/a%20b.mp4", "http://127.0.0.1:83/dn2.ca.archive.org/a%20b.mp4",
                          "http://127.0.0.1:81/dn3.us.archive.org/a%20b.mp4", "http://127.0.0.1:81/dn4.us.archive.org/a%20b.mp4"])
        #expect(FixedFeed(arguments: ["LATV", "-FixedHosts", hosts]) == nil)
    }

    @Test @MainActor
    func videosCome_inTheOrderOfTheList() async throws {
        // Arrange
        let server = try await LocalServer { request in
            request.target == "/list" ? .json((0..<40).map { "fixed-\($0)" }) : .init(status: 404)
        }
        let source = FixedFeed(server: server.url).source()

        // Act
        var names: [String] = []
        for _ in 0..<500 where names.count < 30 {
            if let next = source.descriptor(after: nil, context: FeedContext(recent: names)) {
                names.append(next.identifier.identifier)
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        // Assert
        #expect(names == (0..<30).map { "fixed-\($0)" })
    }

    @Test
    func startingPlaces_areSpread_andTheSameInEveryRun() {
        let shares = (0..<200).map { FixedFeed.startShare("fixed-\($0)") }
        #expect(shares == (0..<200).map { FixedFeed.startShare("fixed-\($0)") } && shares.allSatisfy { (0..<1).contains($0) })
        for quarter in 0..<4 { #expect(shares.filter { Int($0 * 4) == quarter }.count > 25) }
        #expect(StartPositionPolicy.startPosition(duration: 600, startsAtBeginning: false, share: 0.5) == 270)
        #expect(StartPositionPolicy.startPosition(duration: 600, startsAtBeginning: true, share: 0.5) == 0)
    }
}
