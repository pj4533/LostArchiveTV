import Testing
import Foundation
@testable import LATV

struct AppRuntimeTests {
    
    @Test
    func testHostIsDetected() {
        #expect(AppRuntime.isRunningTests)
    }
    
    /// Protects the owner's data when the tests run on a real phone.
    @Test
    func appDefaultsAreNotTheRealOnesDuringTests() {
        let key = "AppRuntimeTests-probe"
        defer { UserDefaults.app.removeObject(forKey: key) }
        
        UserDefaults.app.set(true, forKey: key)
        
        #expect(UserDefaults.app !== UserDefaults.standard)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }
    
    /// Nor what the owner has in iCloud.
    @Test @MainActor
    func syncDoesNotExistDuringTests() {
        #expect(ICloudSync.shared == nil)
    }
}
