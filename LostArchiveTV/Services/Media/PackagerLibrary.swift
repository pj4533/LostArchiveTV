import Foundation

#if canImport(Packager)
import Packager
#elseif PACKAGER_REQUIRED
#error("A release needs Packager.xcframework. Run scripts/packager/build.sh first.")
#endif

/// What is known about the C library with FFmpeg and dav1d, which reads the films iOS has no reader or
/// decoder for. It is not in git: `scripts/packager/build.sh` builds it, and the app also builds without it.
/// `PACKAGER_REQUIRED` is set by `scripts/testflight.sh`, so that no release goes out without the library.
enum PackagerLibrary {
    /// Licence, configure line, versions, readers and decoders of the library, one kind per line.
    /// Nil in a build without the library.
    static let configuration: String? = {
        #if canImport(Packager)
        return String(cString: packager_configuration())
        #else
        return nil
        #endif
    }()

    static var isIncluded: Bool { configuration != nil }
}
