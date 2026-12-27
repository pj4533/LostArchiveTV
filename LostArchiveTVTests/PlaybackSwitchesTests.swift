//
//  PlaybackSwitchesTests.swift
//  LostArchiveTVTests
//

import Testing
@testable import LATV

struct PlaybackSwitchesTests {
    private func settings(_ arguments: [String], external: Bool = false) -> MethodRouter.Settings {
        PlaybackSwitches.settings(arguments: arguments, hasExternalRoute: external)
    }

    /// A kind of film that is switched on changes its line here.
    @Test func whatIsOn() {
        let settings = PlaybackSwitches.settings(arguments: ["LATV", "-other", "direct"], hasExternalRoute: false, hasPackager: true)
        #expect(settings.methods == [.direct, .indexed, .packagedCopy, .packagedConvert])
        #expect(settings.indexed == [.relabelled, .silentSound])
        #expect(!settings.offersDiscImages)
        #expect(!settings.hasExternalRoute)
        #expect(settings.heavyFrom == 8_000_000)
    }

    @Test func theExternalRoute_isPassedOn() {
        #expect(settings([], external: true).hasExternalRoute)
    }

    @Test func launchArguments_replaceTheSwitches() {
        let settings = settings(["LATV", "-Methods", "direct,indexed", "-Indexed", "soundApart, heavy"])
        #expect(settings.methods == [.direct, .indexed])
        #expect(settings.indexed == [.soundApart, .heavy])
        #expect(settings.heavyFrom == PlaybackSwitches.heavyFrom)
        #expect(self.settings(["LATV", "-HeavyFrom", "4"]).heavyFrom == 4_000_000)
        for wrong in ["", "0", "-1", "many"] {
            #expect(self.settings(["-HeavyFrom", wrong]).heavyFrom == PlaybackSwitches.heavyFrom)
        }
    }

    /// A checkout without `Packager.xcframework` still builds and runs.
    @Test func withoutTheLibrary_thePackagedMethodsAreOff() {
        func methods(_ words: String, hasPackager: Bool) -> Set<PlaybackMethod> {
            PlaybackSwitches.settings(arguments: ["-Methods", words], hasExternalRoute: false, hasPackager: hasPackager).methods
        }
        #expect(methods("direct,indexed,packagedCopy,packagedConvert", hasPackager: false) == [.direct, .indexed])
        #expect(methods("direct,indexed,packagedCopy,packagedConvert", hasPackager: true) == [.direct, .indexed, .packagedCopy, .packagedConvert])
        #expect(methods("packagedCopy", hasPackager: false) == [.direct])
    }

    @Test func unusableArguments_leaveNoVideoWithoutAWay() {
        for arguments in [["-Methods"], ["-Methods", ""], ["-Methods", "Direct"], ["-Indexed"]] {
            #expect(settings(arguments) == settings([]), "\(arguments)")
        }
        #expect(settings(["-Methods", "indexed,nonsense"]).methods == [.indexed])
        #expect(settings(["-Indexed", "nonsense"]).indexed == [])
    }
}
