//
//  CarriedFormats.swift
//  LostArchiveTV
//

import Foundation

/// The kinds of picture and sound that AVPlayer plays when this app hands them over in fragments. Names as in `SampleEntry.format`.
///
/// AVPlayer takes less in fragments than in a plain file, and it often says nothing: the picture stays black, or the film is silent.
/// So a kind is on this list only because `CarriedFormatTests` has seen its pictures and heard its sound. Anything else is refused.
enum CarriedFormats {
    static let pictures: Set<String> = ["avc1", "hvc1", "mp4v.20.0", "jpeg", "mp4v.6c"]
    static let sounds: Set<String> = ["mp4a.40.2", "ac-3", "ec-3", ".mp3", "alac", "Opus", "sowt", "twos", "ulaw", "alaw", "ima4"]
}
