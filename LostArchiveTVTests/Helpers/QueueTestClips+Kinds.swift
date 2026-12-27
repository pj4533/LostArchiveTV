import Foundation
import Testing
@testable import LATV

extension QueueTestClips {
    /// A clip that does not end in `.mp4`, see docs/clip_types.md.
    static func file(_ name: String, type: String) throws -> URL {
        try #require(Bundle(for: TestVideoServer.self).url(forResource: name, withExtension: type), "\(name).\(type)")
    }
}
