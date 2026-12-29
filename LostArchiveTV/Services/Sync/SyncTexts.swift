//
//  SyncTexts.swift
//  LostArchiveTV
//
//  What the user reads about sync. It never says "up to date": iCloud does not tell when something has arrived.
//

import Foundation

enum SyncTexts {
    static func number(_ count: Int, _ one: String, _ many: String? = nil) -> String {
        "\(count.formatted()) \(count == 1 ? one : many ?? one + "s")"
    }

    /// "4 presets and 31 favorites"
    static func counts(_ counts: SyncCounts) -> String {
        "\(number(counts.presets, "preset")) and \(number(counts.favorites, "favorite"))"
    }

    /// Joins what is not zero: "2 presets, 12 favorites and 19 videos"
    private static func list(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    private static func part(_ count: Int, _ one: String) -> String? {
        count == 0 ? nil : number(count, one)
    }

    /// - Parameter naming: Says which presets, for a text that does not name them elsewhere
    private static func removed(_ changes: SyncChanges, naming: Bool = false) -> String {
        let presets = part(changes.presetsRemoved.count, "preset").map { naming ? "\($0) (\(names(changes.presetsRemoved)))" : $0 }
        return list([presets, part(changes.favoritesRemoved, "favorite"),
              changes.videosRemoved == 0 ? nil : number(changes.videosRemoved, "video") + " in other presets",
              changes.collectionsRemoved == 0 ? nil : number(changes.collectionsRemoved, "collection") + " in other presets"])
    }

    private static func added(_ changes: SyncChanges) -> String {
        list([part(changes.presetsAdded.count, "preset"), part(changes.favoritesAdded, "favorite"),
              changes.videosAdded == 0 ? nil : number(changes.videosAdded, "video") + " in other presets",
              changes.collectionsAdded == 0 ? nil : number(changes.collectionsAdded, "collection") + " in other presets"])
    }

    // MARK: - Choosing

    static func title(_ choice: SyncChoice, kind: String) -> String {
        switch choice {
        case .merge: "Merge Both"
        case .useCloud: "Use iCloud"
        case .useDevice: "Use This \(kind)"
        }
    }

    /// What a choice does, in the numbers that were worked out for it.
    static func effect(_ choice: SyncChoice, of outcome: SyncOutcome, in preview: SyncPreview, kind: String) -> String {
        var lines: [String] = []
        switch choice {
        case .merge:
            lines.append("Keeps everything from both. Nothing is removed.")
            if !outcome.here.presetsJoined.isEmpty {
                lines.append("Joins presets with the same name: \(names(outcome.here.presetsJoined)).")
            }
            let back = list([part(outcome.bringsBack.presets, "preset"), part(outcome.bringsBack.favorites, "favorite")])
            if !back.isEmpty { lines.append("Brings back \(back) deleted on another device.") }
        case .useCloud:
            let places = preview.othersInMyLibrary ? "this \(kind) and the devices that already sync with it" : "this \(kind)"
            lines.append(outcome.here.removesSomething ? "Removes from \(places): \(removed(outcome.here))." : "Removes nothing.")
            if !added(outcome.here).isEmpty { lines.append("Adds: \(added(outcome.here)).") }
            if changesDetails(outcome.here) { lines.append("Names and details are those in iCloud.") }
        case .useDevice:
            lines.append(outcome.elsewhere.removesSomething
                ? "Removes from iCloud and from your other devices: \(removed(outcome.elsewhere)). Each device keeps a copy that can be put back."
                : "Removes nothing.")
            if !added(outcome.elsewhere).isEmpty { lines.append("Adds there: \(added(outcome.elsewhere)).") }
            if changesDetails(outcome.elsewhere) { lines.append("Names and details are those on this \(kind).") }
        }
        return lines.joined(separator: " ")
    }

    /// Why a choice is not there. Nil when all are.
    static func missing(in preview: SyncPreview, kind: String) -> String? {
        let lines = [
            preview.offered.contains(.useCloud) ? nil
                : "“\(title(.useCloud, kind: kind))” is not offered, because everything on this \(kind) is also in iCloud. “Merge Both” gives you exactly what is in iCloud.",
            preview.offered.contains(.useDevice) ? nil
                : "“\(title(.useDevice, kind: kind))” is not offered, because everything in iCloud is also on this \(kind). “Merge Both” gives iCloud exactly what is on this \(kind)."
        ].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private static func changesDetails(_ changes: SyncChanges) -> Bool {
        changes.favoritesChanged > 0 || !changes.presetsChanged.isEmpty
    }

    /// At most three names, and how many more there are
    static func names(_ names: [String]) -> String {
        let shown = names.prefix(3).map { "“\($0)”" }
        return list(names.count > 3 ? shown + ["\(names.count - 3) more"] : shown)
    }

    static func confirmation(_ choice: SyncChoice, of outcome: SyncOutcome, in preview: SyncPreview, kind: String) -> String {
        let presets = (choice == .useCloud ? outcome.here : outcome.elsewhere).presetsRemoved
        let effect = effect(choice, of: outcome, in: preview, kind: kind)
        let named = presets.isEmpty ? effect : "\(effect)\n\nPresets removed: \(names(presets))."
        return named + "\n\n" + (choice == .useCloud ? "A copy is kept on this \(kind)."
            : "A device that would lose a lot asks first. If it keeps everything, all of it comes back here too.")
    }

    // MARK: - What has happened

    static func done(_ changes: SyncChanges) -> String {
        let added = added(changes), removed = removed(changes, naming: true)
        let sentences = [added.isEmpty ? nil : "Added from iCloud: \(added).",
                         changes.presetsJoined.isEmpty ? nil : "Joined presets with the same name: \(names(changes.presetsJoined)).",
                         removed.isEmpty ? nil : "Removed here: \(removed)."].compactMap { $0 }
        return sentences.isEmpty ? "Sync is on. Nothing had to be changed here." : sentences.joined(separator: " ")
    }

    /// What an answer of the user has done. Whether anything has arrived in iCloud is not known.
    static func done(_ choice: SyncChoice?, _ outcome: SyncOutcome, kind: String) -> String {
        guard choice == .useDevice else { return done(outcome.here) }
        return "iCloud gets the \(counts(outcome.lists.counts)) of this \(kind) in place of what it had. Your other devices follow. "
            + "One that would lose a lot asks first."
    }

    static func turnedOff(kind: String) -> String {
        "iCloud Sync is off. Everything is still on this \(kind), and your other devices keep what they have."
    }

    /// Nothing was found, and this device has begun. Whether anything gets to iCloud is not known.
    static func started(_ counts: SyncCounts, kind: String) -> String {
        "Sync is on. \(self.counts(counts)) from this \(kind) will be sent to iCloud."
    }

    /// While no other device was seen, nothing shows that sync works.
    static func alone(kind: String) -> String {
        "No other device has been seen yet. Check that this \(kind) is signed in to iCloud, and turn on iCloud Sync on your other device."
    }

    /// A large removal that was held back.
    static func hold(_ hold: SyncHold, kind: String) -> String {
        let from = hold.from.isEmpty ? "Another device" : "Your \(list(hold.from))"
        let gone = gone(before: hold)
        let presets = hold.removes.presetsRemoved.isEmpty ? "" : " Presets: \(names(hold.removes.presetsRemoved))."
        return "\(from) removed \(removed(hold.removes)). They are still on this \(kind).\(presets)"
            + (gone.isEmpty ? "" : " \(gone) went before that. “Keep Them” brings these back too.")
            + " “Keep Them” also puts all of it back on your other devices."
    }

    /// What was removed here before the limit was reached: "1 preset and 2 favorites"
    private static func gone(before hold: SyncHold) -> String {
        let presets = Set(hold.already.compactMap { if case .preset(let id) = $0 { id } else { nil } })
        let videos = hold.already.filter { if case .video(_, let id) = $0 { !presets.contains(id) } else { false } }.count
        let favorites = hold.already.filter { $0.presetID == nil }.count
        return list([part(presets.count, "preset"), part(favorites, "favorite"), part(videos, "video")])
    }

    /// After “Keep Them”. Whether anything has arrived in iCloud is not known.
    static func kept(_ hold: SyncHold) -> String {
        let gone = gone(before: hold)
        return "Kept \(removed(hold.removes))." + (gone.isEmpty ? "" : " Brought back \(gone) that went before.")
            + " All of it is put back on your other devices too."
    }

    static func confirmation(_ hold: SyncHold, kind: String) -> String {
        "This removes \(removed(hold.removes)) from this \(kind). A copy is kept on this \(kind)."
    }

    static func failure(_ failure: ICloudSync.Failure, kind: String) -> String {
        switch failure {
        case .needsNewerApp: "Your other device has a newer version of this app. Update the app here to sync. Nothing was changed."
        case .unavailable: "iCloud is not available to this app. Nothing was changed."
        case .noRoom: "This is too much for iCloud’s space for this app. Nothing was changed."
        case .noCopy: "This \(kind) has no room for a safety copy, so nothing was changed."
        case .notSaved: "This could not be saved on this \(kind). iCloud Sync was left as it was."
        }
    }

    /// Longer words about the status. Nil when there is nothing to say.
    static func explanation(_ status: ICloudSync.Status, kind: String) -> String? {
        switch status {
        case .off, .on, .held: nil
        case .choose: "Something else was found in iCloud. Until you choose what to keep, it is left alone."
        case .noRoom: "This is too much for iCloud’s space for this app. New changes stay on this \(kind)."
        case .unavailable: "iCloud is not available to this app. Everything is still here."
        case .paused(.waiting): "Waiting for iCloud. Everything is still here. Check that this \(kind) is signed in to iCloud."
        case .paused(.account): "iCloud changed on this \(kind). Everything is still here, and nothing was changed."
        case .paused(.needsNewerApp): "Your other device has a newer version of this app. Update the app here to sync. Nothing was changed."
        case .paused(.copyMissing): "This \(kind) has no room for a safety copy, so nothing was changed."
        case .paused(.unexplainedLoss): "Sync stopped because something did not add up. Everything is still here."
        case .paused(.memoryUnreadable): "What sync knows could not be read on this \(kind). Everything is still here. Turn sync off, and then on again."
        }
    }

    /// One or two words for the row in Settings
    static func short(_ status: ICloudSync.Status) -> String {
        switch status {
        case .off: "Off"
        case .on: "On"
        case .choose, .held: "Needs Your Choice"
        case .noRoom: "Too Much to Sync"
        case .unavailable: "Not Available"
        case .paused(.waiting): "Waiting for iCloud"
        case .paused(.needsNewerApp): "Update Needed"
        case .paused: "Paused"
        }
    }

    // MARK: - Copies

    /// Why a copy was made. Saved with the copy.
    enum Reason {
        static let removal = "before a removal from another device"
        static let joining = "before joining presets with the same name"
        static let puttingBack = "before putting back a copy"

        static func before(_ choice: SyncChoice?, kind: String) -> String {
            choice.map { "before “\(title($0, kind: kind))”" } ?? "before turning on"
        }

        static func cloud(kind: String) -> String { "from iCloud, before “\(title(.useDevice, kind: kind))”" }
    }
}
