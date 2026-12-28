import Foundation
import Testing
@testable import LATV

struct KeyValueCloudStoreTests {
    /// On a real phone the store holds the owner's data.
    @MainActor
    @Test
    func theRealStore_isNeverMadeDuringTests() {
        #expect(KeyValueCloudStore() == nil)
    }

    @Test
    func reasonsOfTheSystem_areTranslated() {
        func change(_ reason: Int?) -> CloudChange {
            var info: [AnyHashable: Any] = [NSUbiquitousKeyValueStoreChangedKeysKey: ["a", "b"]]
            info[NSUbiquitousKeyValueStoreChangeReasonKey] = reason
            return KeyValueCloudStore.change(from: info)
        }
        #expect(change(NSUbiquitousKeyValueStoreServerChange) == .arrived(keys: ["a", "b"]))
        #expect(change(NSUbiquitousKeyValueStoreInitialSyncChange) == .initialDownload)
        #expect(change(NSUbiquitousKeyValueStoreQuotaViolationChange) == .quota)
        #expect(change(NSUbiquitousKeyValueStoreAccountChange) == .account)
        #expect(change(99) == .arrived(keys: ["a", "b"]))
        #expect(KeyValueCloudStore.change(from: nil) == .arrived(keys: []))
    }
}
