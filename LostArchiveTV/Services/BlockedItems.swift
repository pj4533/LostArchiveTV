//
//  BlockedItems.swift
//  LostArchiveTV
//

import Foundation

/// Items of the Internet Archive that the app never plays, whatever leads to them.
///
/// None of them has a file that iOS plays by itself, so nothing that anybody could watch before is gone. They would come up as soon
/// as other kinds of files are offered. Leaving out their collections is not enough: a collection can be turned on by hand, and a
/// saved preset keeps it.
///
/// `VideoResolver` refuses them, and everything that plays goes through it. Home does not pick them and Search does not list them,
/// so that nobody meets a place without a video. A favorite stays in its list, because the app never deletes what somebody saved.
/// To let an item in again, delete its line.
enum BlockedItems {
    static let all = unsuitable.union(heldDiscs)

    static func contains(_ identifier: String) -> Bool { all.contains(identifier) }

    /// Decided on 26 December 2026.
    private static let unsuitable: Set<String> = [
        "PTLE0002_dirt-busters",
        "PTLE0006_stargazing-5",
        "PTLE0007_dreamboys",
        "PTLE0008_up-the-stakes",
        "PTLE0009_shoot-to-thrill",
        "PTLE0013_encounters",
        "PTLE0017_strike-zone-3",
        "PTLE0019_i-do",
        "PTLE0020_what-the-big-boys-eat",
        "PTLE0021_straight-studs-2",
        "PTLE0022_obsession",
        "PTLE0023_on-a-rainy-day",
        "PTLE0025_out-of-control",
        "PTLE0027_illustrated-men",
        "PTLE0028_strictly-sex",
        "PTLE0029_stardust-11",
        "PTLE0030_new-wave-hookers-6",
        "PTLE0031_my-neighbors-wife",
        "PTLE0034_assanova",
        "PTLE0036_three-free-feature-movies-6943",
        "TerrificSexByDr.Ruth1985",
    ]

    /// Disc images whose metadata do not say enough about what is on them. Held back until somebody has looked at them, also when
    /// `PlaybackSwitches.offersDiscImages` is on.
    private static let heldDiscs: Set<String> = [
        "DOPE266",
        "apdvd",
        "Board..Methadone",
        "DOPE442",
        "Dope127_201401",
        "Dope128",
        "Dope142",
        "MEDMJ2000",
    ]
}
