import Foundation
import Testing
@testable import LATV

struct SyncPageTests {
    private let page = SyncPage(libraries: ["library"], kind: "iPad", written: syncTestDate,
                                state: .started(.of([.sync("p", "Trains", videos: ["v"], collections: ["c"])], favorites: ["f"]), device: "device00"))

    private func packed(_ json: String) throws -> Data {
        Data([1]) + (try (Data(json.utf8) as NSData).compressed(using: .zlib) as Data)
    }

    private func reading(_ values: [String: Data]) -> CloudReading {
        CloudReading(values: values, prefix: syncTestPrefix)
    }

    /// A page as the first released format wrote it. Never write it anew: it has to stay readable.
    private static let formatOne = [
        "Aa1US27bMBC9ijFrSRb1sWTvZCdedVGg2VVFwYi0TVgfh2KUuoaA3KHbFl33Ct32JjlBj1CSkgU7KJ0swgUJkvN5782QB1hVvMACZsiCLSsJzIC9xwQsyNkt",
        "x5zRGmYf+83eRsPF3vbgkwUFK1lxX2j/WmBBYXaAFW4qzoRyPYDruqE30cdq0mdZdV+qnLE7jNgCQhuWyQCw9VdT7N1m0FrQKHtMCKe1dIWNELt6lo7TMebZ",
        "hjXUqfg6HZPqocwrTNJxl+64Ogw7xS6QqLMqz2kmWFXKKLhZU7qt5THRkKPI71A4Xqh5cIku8By5EUzkCtMCr/78GqWQkBRGf39++w2tRLfT6NQ0YD5n1Sor",
        "QnMqKLGlJMWLQkRvJMRp0vPd/xTZcZqzck35oAmSWAYtkOf4wYkaN2odnfEa5OBmOaJW6yGT1VRoARZREi2XV4l9PUGuHaAktudRuLCT+dyVVQl97zruhDqC",
        "1W7HAl5W35P9Gd2hr/GX/cnFVF70KHrKl6P4pii+JlPighrrKa3QST2HOF09+6Z6evyekKfHH31bSWQ5zqihPZChPbSmZed2gczERGaiuDSM0EoTSd4t7ZsN",
        "tRdVsVNFtj/Q7i+41L0yTGBmezC9wRXL6aIP9bzFTDhe8/gCE9egPav/Z/Vc0IvUwjem9jz/ayiFJkph2w0LHuTPK6iEEXtoMvWkTfsP"
    ].joined()

    @Test
    func formatOne_staysReadable() throws {
        let page = try SyncPageCoder.page(#require(Data(base64Encoded: Self.formatOne))).get()
        let lists = page.state.plainLists
        #expect(page.format == 1)
        #expect(page.libraries == ["library-1", "library-2"])
        #expect(page.kind == "iPad")
        #expect(lists.presets.map(\.name) == ["Café “Ad” 📺"])
        #expect(lists.presets.map(\.enabledCollections) == [["avgeeks", "prelinger"]])
        #expect(lists.presets.first?.videoNames == ["ALF-The-Complete-Series", "prelinger_ad/1"])
        #expect(lists.favorites.map(\.identifier) == ["000526"])
        #expect(lists.favorites.first?.startPosition == 42.5)
        #expect(lists.favorites.first?.timestamp?.timeIntervalSinceReferenceDate == 773_000_000.25)
        #expect(page.state.isRemoved(.favorite("deleted-item")))
    }

    @Test
    func aPage_isReadAsItWasWritten() throws {
        #expect(try SyncPageCoder.page(SyncPageCoder.data(page)).get() == page)
    }

    @Test
    func fieldsOfALaterApp_areIgnored() throws {
        let json = #"{"format":2,"minimum":1,"libraries":["l"],"kind":"iPad","written":0,"new":true,"state":{"presets":{},"favorites":{"f":{"p":{"a":{"d":5},"n":1},"f":{"v":{"title":"T","collection":"c","address":"a","start":0},"s":{"count":5,"device":"d"}}}}}}"#
        let page = try SyncPageCoder.page(packed(json)).get()
        #expect(page.format == 2)
        #expect(page.state.hasFavorite("f"))
    }

    @Test
    func aNewerFormat_isReported_evenWhenItsStateLooksDifferent() throws {
        #expect(SyncPageCoder.page(try packed(#"{"minimum":2,"state":[1,2]}"#)) == .failure(.needsNewerApp))
        #expect(SyncPageCoder.page(Data([2, 3, 4])) == .failure(.needsNewerApp))
    }

    @Test
    func damagedValues_areUnreadable() throws {
        var tooHigh = page
        tooHigh.state.favorites["f"]?.field.stamp.count = SyncState.countLimit + 1
        let values = [Data(), Data([1]), Data([1, 2, 3]), try packed("{}"), try packed(#"{"minimum":1}"#), try SyncPageCoder.data(tooHigh)]
        for value in values {
            #expect(SyncPageCoder.page(value) == .failure(.unreadable))
        }
    }

    @Test
    func reading_skipsWhatItCannotRead_andNeverTakesItForEmpty() throws {
        // Arrange - one page is damaged, one is newer, and there are other values in the store
        var values = try DeviceSet("device00", page.state).values()
        values["t1.device00.3"] = Data([1, 9, 9])
        values["t1.device00.4"] = Data([7])
        values["t1.reset"] = Data("reset-id".utf8)
        values["t1.device00.9"] = Data([7])
        values["t1.short.0"] = Data([7])
        values["other"] = Data(count: 100)

        // Act
        let reading = reading(values)

        // Assert
        #expect(reading.unreadable == 1)
        #expect(reading.needsNewerApp)
        #expect(reading.reset == "reset-id")
        #expect(reading.sets["device00"]?.pages.keys.sorted() == [0, 1, 2, 5, 6, 7])
        #expect(reading.sets["device00"]?.isComplete == false)
        #expect(reading.sets.count == 1)
        #expect(reading.bytes == values.reduce(0) { $0 + $1.key.utf8.count + $1.value.count })
    }

    @Test
    func keys_areShort_andDebugBuildsStayAway() {
        #expect(SyncKey.page(7, of: "abcd1234", prefix: "s1d.") == "s1d.abcd1234.7")
        #expect(SyncKey.page(7, of: "abcd1234", prefix: "s1d.").utf8.count <= 14)
        #expect(SyncKey.parse("s1d.abcd1234.7", prefix: "s1.") == nil)
        #expect(SyncKey.parse("s1.abcd1234.7", prefix: "s1d.") == nil)
        #expect(SyncKey.parse("s1.abcd1234.7", prefix: "s1.").map { $0 == ("abcd1234", 7) } == true)
        #expect(SyncKey.parse(SyncKey.reset(prefix: "s1."), prefix: "s1.") == nil)
        for _ in 0..<20 {
            #expect(SyncKey.parse(SyncKey.page(0, of: SyncKey.newDevice(), prefix: "s1."), prefix: "s1.") != nil)
        }
        #if DEBUG
        #expect(SyncKey.prefix == "s1d.")
        #else
        #expect(SyncKey.prefix == "s1.")
        #endif
    }

    @Test
    func libraries_areFoundThroughOtherDevices() throws {
        let sets = [DeviceSet("aaaaaaaa", page.state, libraries: ["1"]), DeviceSet("bbbbbbbb", page.state, libraries: ["1", "2"]),
                    DeviceSet("cccccccc", page.state, libraries: ["2", "3"]), DeviceSet("dddddddd", page.state, libraries: ["4"])]
        let reading = try CloudReading(sets)
        #expect(reading.mine(["1"]).map(\.device) == ["aaaaaaaa", "bbbbbbbb", "cccccccc"])
        #expect(reading.foreign(["1"]).map(\.device) == ["dddddddd"])
        #expect(reading.mine([]).isEmpty)
    }

    @Test
    func room_countsWhatIsReplaced() {
        let half = CloudReading.byteLimit / 2
        let reading = reading(["t1.device00.0": Data(count: half), "other": Data(count: half - 100)])
        #expect(reading.hasRoom(for: ["t1.device00.0": Data(count: half)]))
        #expect(!reading.hasRoom(for: ["t1.device00.1": Data(count: 200)]))
        let full = self.reading(Dictionary(uniqueKeysWithValues: (0..<CloudReading.keyLimit).map { ("k\($0)", Data()) }))
        #expect(!full.hasRoom(for: ["one more": Data()]))
        #expect(full.hasRoom(for: ["k1": Data(count: 10)]))
    }

    @Test
    func aPage_isOnlyWrittenWhenItSaysSomethingElse() throws {
        // Arrange
        let device = "device00"
        let start = SyncStart.apply(.merge, lists: .of(favorites: ["f"]), cloud: SyncState(), mine: SyncState(), isFirst: true,
                                    seeds: .keep, alfWasDeleted: false, device: device, now: syncTestDate)
        var memory = SyncMemory(turningOn: start, after: nil, device: device, vendor: "v", joining: [], reset: nil, now: syncTestDate)
        let first = memory.pages(besides: reading([:]), kind: "iPhone", now: syncTestDate)
        let stored = try reading(DeviceSet(device: device, pages: first).values())

        // Assert - all of them at first, empty ones too, then only those that changed, whatever the time
        #expect(first.keys.sorted() == Array(0..<8))
        #expect(memory.pages(besides: stored, kind: "iPad", now: .distantFuture).isEmpty)
        memory.note(.favorite("f"))
        #expect(memory.pages(besides: stored, kind: "iPhone", now: syncTestDate).keys.sorted() == [SyncState.page(of: "f")])
        memory.libraries.append("z")
        #expect(memory.pages(besides: stored, kind: "iPhone", now: syncTestDate).count == 8)
    }
}
