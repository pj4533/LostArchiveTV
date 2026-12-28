//
//  TrimTimeFormat.swift
//  LostArchiveTV
//

import Foundation

/// Times on the trim screen, as exact as the present zoom allows.
enum TrimTimeFormat {
    /// 1, 0.1 or 0.01 seconds: what a finger can still choose when a point of the strip is that long.
    static func step(secondsPerPoint: Double) -> Double {
        secondsPerPoint >= 1 ? 1 : secondsPerPoint >= 0.1 ? 0.1 : 0.01
    }

    /// 12:03, 12:03.4 or 1:12:03.37. Rounded down, so that nothing seems to end behind the end of the video.
    /// - Parameter hours: whether to show hours even when there are none, so that all times of a long video look alike.
    static func string(_ seconds: Double, step: Double, hours: Bool) -> String {
        let digits = step >= 1 ? 0 : step >= 0.1 ? 1 : 2
        let parts = [1, 10, 100][digits]
        let limited = seconds.isFinite ? min(max(0, seconds), 1e9) : 0
        // A tiny bit more, because 0.29 is a little less than 29 hundredths
        let units = Int((limited * Double(parts) + 1e-6).rounded(.down))
        let whole = units / parts

        var text = hours ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
        if digits > 0 { text += String(format: ".%0\(digits)d", units % parts) }
        return text
    }

    /// For VoiceOver
    static func words(_ seconds: Double) -> String {
        let tenths = (max(0, seconds.isFinite ? seconds : 0) * 10).rounded()
        let isWhole = tenths.truncatingRemainder(dividingBy: 10) == 0
        return Duration.seconds(tenths / 10).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide,
                                                             fractionalPart: isWhole ? .hide : .show(length: 1)))
    }
}
