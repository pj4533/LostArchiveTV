//
//  PlaybackQueue+Verdicts.swift
//  LostArchiveTV
//
//  When the queue stops trying to play a video. There are two ways: a `Proof` that it cannot be played at all, or a `Need`
//  for something that this build does not have. Everything else is tried again for ever.
//

import Foundation

/// What was found out about an item or a file that seems to be gone. Kept while the slot itself comes and goes.
struct GoneEvidence {
    /// When the metadata service answered without a list of files. The first and the last time.
    var empties: [Double] = []
    /// The first and the last time that every server refused the file.
    var looks: [StatusEvidence.Look] = []
    /// The last time that fresh metadata named these servers.
    var listings: [Double] = []

    mutating func add(_ time: Double) { empties = [empties.first ?? time, time] }
    mutating func add(_ look: StatusEvidence.Look) { looks = looks.isEmpty ? [look] : [looks[0], look] }
}

extension PlaybackQueue {
    // MARK: - What the metadata says

    /// The item has a complete list of files, so it exists.
    func itemIsListed(_ slot: QueueSlot) {
        evidence[slot.identifier] = nil
        guard slot.descriptor.isRetry, let key = fileKey(of: slot), evidence[key] != nil else { return }
        evidence[key]?.listings.append(now)
        if let count = evidence[key]?.listings.count, count > 20 { evidence[key]?.listings.removeFirst(count - 20) }
    }

    /// - Returns: nil when nothing is certain yet.
    func weigh(_ failure: PlaybackFailure, about slot: QueueSlot, isBlocked: Bool) -> Verdict? {
        let answers: [MetadataEvidence.Answer]
        switch failure {
        case .needs(let need): return .setAside(need)
        case .itemIsDark: answers = [.dark]
        case .noVideoInItem: answers = [.noVideo]
        case .everyVideoPrivate: answers = [.allPrivate]
        case .itemMissing:
            evidence[slot.identifier, default: GoneEvidence()].add(now)
            answers = (evidence[slot.identifier]?.empties ?? []).map { .empty(at: $0) }
        default: return nil
        }
        let controls = configuration.inspector.record.metadataTimes(besides: slot.identifier)
        let found = MetadataEvidence(answers: answers, controls: controls, isBlocked: isBlocked)
        if let proof = Proof.from(metadata: found, rules: configuration.proof) { return .proven(proof) }
        // Usually other lookups show whether the service works. In a feed with nothing else, somebody has to ask.
        let first = evidence[slot.identifier]?.empties.first ?? now
        if !controls.contains(where: { $0 > first }) {
            Task { [inspector = configuration.inspector, item = slot.identifier] in await inspector.askAboutAnother(item) }
        }
        return nil
    }

    /// When a second answer can show something. A first wait is short, because most trouble is over soon.
    func earliestProof(_ slot: QueueSlot, _ failure: PlaybackFailure) -> Double {
        guard failure == .itemMissing, slot.waits > 0, let first = evidence[slot.identifier]?.empties.first else { return 0 }
        return first + configuration.proof.gap
    }

    // MARK: - What the servers say

    private func fileKey(of slot: QueueSlot) -> String? { slot.descriptor.chosenFile.map { "\(slot.identifier)/\($0)" } }

    /// Every source says that it has no such file, or refuses it. Asks once more, in a way that shows who said what.
    func askServers(about slot: QueueSlot) {
        let sources = slot.sources.filter { slot.unfit[$0.file.name] == nil }
        slot.state = .waiting
        // In case that no answer comes
        slot.retryAt = now + 30
        slot.resolveTask = Task { [weak self, weak slot, inspector = configuration.inspector, item = slot.identifier, number = slot.loadNumber] in
            let answers = await inspector.answers(of: sources, item: item)
            let isBlocked = await inspector.isBlocked
            guard let self, let slot, slot.loadNumber == number else { return }
            slot.resolveTask = nil
            self.serversAnswered(slot, answers, isBlocked: isBlocked)
            self.update()
        }
    }

    private func serversAnswered(_ slot: QueueSlot, _ answers: [URL: StatusAnswer?], isBlocked: Bool) {
        let statuses = answers.mapValues { $0?.status }
        SwipeMetrics.event("slot_inspected", [
            "feed": configuration.feedName, "id": slot.identifier, "blocked": "\(isBlocked)",
            "statuses": statuses.values.map { $0.map(String.init) ?? "none" }.sorted().joined(separator: ","),
        ])
        guard let key = fileKey(of: slot) else { return wait(slot, .fileMissing) }
        if statuses.values.contains(where: { $0.map { (200..<300).contains($0) } ?? false }) {
            evidence[key] = nil
            return wait(slot, .badAnswer)
        }
        // While nobody answers, nothing is learned
        guard statuses.values.allSatisfy({ $0.map { [401, 403, 404, 410].contains($0) } ?? false }) else { return wait(slot, .badAnswer) }
        evidence[key, default: GoneEvidence()].add(StatusEvidence.Look(at: now, statuses: statuses, hosts: answers.compactMapValues { $0?.host }))
        guard let known = evidence[key] else { return wait(slot, .fileMissing) }
        let record = configuration.inspector.record, item = slot.identifier
        let hosts = Set(known.looks.flatMap(\.refusing))
        let found = StatusEvidence(
            looks: known.looks, listings: known.listings,
            served: Dictionary(uniqueKeysWithValues: hosts.map { ($0, record.fileTimes(host: $0, besides: item)) }),
            strangers: hosts.filter { record.addresses(on: $0, besides: item).isEmpty },
            elsewhere: record.permanentTimes(besides: item), isBlocked: isBlocked)
        guard let proof = Proof.from(statuses: found, rules: configuration.proof) else {
            // It is rare that another video plays from the same server just now, so somebody has to ask for one
            if !hosts.isEmpty, !isBlocked {
                Task { [inspector = configuration.inspector] in await inspector.askForAnother(than: item, hosts: hosts) }
            }
            return wait(slot, .fileMissing, notBefore: (known.looks.first?.at ?? now) + configuration.proof.gap)
        }
        // A copy that is there and cannot be played yet is still a copy
        end(slot, slot.unfit.isEmpty ? .proven(proof) : .setAside(missingMethods))
    }

    // MARK: - What the player says

    private var missingMethods: Need { .method(Set(PlaybackMethod.allCases).subtracting(configuration.methods)) }

    /// Every copy was here, and none of them played.
    func everyWayFailed(_ slot: QueueSlot) {
        if slot.doubts.contains(where: { slot.reasons[$0] == .decodeFailed }) { return waitForDecoder(slot) }
        // It has played, so it can. What another copy does says nothing about the one that did, and neither does another way.
        if slot.shown.contains(where: { slot.reasons[$0].map { $0 != .noPicture } ?? false }) { return passDamage(slot) }
        // The player knows only what it was sent. A page in place of the file looks like a file of no known kind, and so does
        // status 403 (iOS 27).
        guard let name = slot.unfit.first(where: { ![.noPicture, .decodeFailed].contains($0.value) })?.key,
              let file = slot.sources.first(where: { $0.file.name == name })?.file else { return conclude(slot) }
        slot.state = .waiting
        slot.retryAt = now + 30
        let sources = slot.sources.filter { $0.file.name == name }
        slot.resolveTask = Task { [weak self, weak slot, inspector = configuration.inspector, item = slot.identifier, number = slot.loadNumber] in
            let isServed = await inspector.isServed(file, from: sources, item: item)
            guard let self, let slot, slot.loadNumber == number else { return }
            slot.resolveTask = nil
            if isServed {
                self.conclude(slot)
            } else {
                self.forgetWays(slot)
                self.askServers(about: slot)
            }
            self.update()
        }
    }

    private func forgetWays(_ slot: QueueSlot) {
        slot.round += 1
        slot.unfit = [:]
        slot.tried = [:]
        slot.reasons = [:]
        slot.failures = [:]
    }

    private func conclude(_ slot: QueueSlot) {
        // The place where it should have started, and the beginning
        let isDoubtful = !slot.doubts.isEmpty
        let found = DecodeEvidence(tried: slot.tried, places: slot.startsOver ? 2 : 1, didDecodeAnother: !isDoubtful)
        let proof = Proof.from(decoding: found, enabled: configuration.methods)
        if isDoubtful { noteDoubts(slot) }
        end(slot, proof.map { .proven($0) } ?? .setAside(missingMethods), isDoubtful: isDoubtful)
    }

    // MARK: - The end

    /// The queue stops trying. This is the only way for a video to be passed over.
    /// - Parameter isDoubtful: the device may be the reason, so it holds only until another video shows its picture.
    func end(_ slot: QueueSlot, _ verdict: Verdict, isDoubtful: Bool = false) {
        let reasons = slot.unfit.values.map(\.logName).sorted().joined(separator: ",")
        switch verdict {
        case .proven(let proof):
            SwipeMetrics.event("slot_failed", ["feed": configuration.feedName, "id": slot.identifier,
                                               "reason": proof.logName, "attempts": "\(slot.attempts)"])
        case .setAside(let need):
            SwipeMetrics.event("set_aside", ["feed": configuration.feedName, "id": slot.identifier, "kind": slot.kindName,
                                             "need": need == .memory ? "memory" : "method", "reason": reasons, "attempts": "\(slot.attempts)"])
        }
        evidence[slot.identifier] = nil
        if let key = fileKey(of: slot) { evidence[key] = nil }
        if let name = slot.descriptor.chosenFile, slot.video != nil {
            endedVideos[slot.identifier, default: [:]][name] = verdict
            let key = VideoKey(item: slot.identifier, file: name)
            if isDoubtful { doubtful.insert(key) } else { doubtful.remove(key) }
        }
        // An item can hold other videos that play
        let isWholeItem = slot.video.map { endedVideos[slot.identifier]?.count ?? 0 >= $0.totalFiles } ?? true
        let twins = allSlots.filter { other in
            guard other !== slot, other.identifier == slot.identifier, !other.isReady else { return false }
            return other.video == nil ? isWholeItem : other.isSameVideo(as: slot)
        }
        for ended in [slot] + twins {
            ended.releasePlayer()
            ended.isSlow = false
            switch verdict {
            case .proven(let proof): ended.state = .unavailable(proof)
            case .setAside(let need): ended.state = .setAside(need)
            }
            // In a list it keeps its place, and up to 30 MB that nobody will watch would come off what the others may hold
            ended.releaseData()
        }
        guard source.isUnordered else { return }
        if isWholeItem { unplayable[slot.identifier] = verdict }
        failureStreak += 1
        if failureStreak >= Self.streakLimit {
            // Short, because there may be nothing left to swipe to
            let step = min(failureStreak - Self.streakLimit, configuration.backoff.count - 1)
            planHold = now + (step >= 0 ? min(configuration.backoff[step], 4) : 1)
        }
    }

    /// Forgets the verdicts that may not hold any more: a server that had lost a file can have it again.
    /// - Parameter everything: the user asked for it.
    func reviewVerdicts(everything: Bool) {
        examineDoubtful()
        let holds: (Verdict) -> Bool = { !everything && $0.isLasting }
        let kept = unplayable.filter { holds($0.value) }
        if kept.count != unplayable.count { unplayable = kept }
        endedVideos = endedVideos.mapValues { $0.filter { holds($0.value) } }.filter { !$0.value.isEmpty }
        for slot in allSlots {
            switch slot.state {
            case .waiting:
                slot.retryAt = now
                slot.waits = 0
            case .unavailable: examineAgain(slot)
            // Loading it once more would cost megabytes and end the same
            case .setAside(let need) where everything || need == .memory: examineAgain(slot)
            default: break
            }
        }
    }

    func examineAgain(_ slot: QueueSlot) {
        if let name = slot.descriptor.chosenFile { endedVideos[slot.identifier]?[name] = nil }
        slot.state = .idle
        clearFailures(slot)
    }

    // MARK: - More than one of the same

    /// The same video has trouble at another place in the feed, and is tried there. A list or a preset with one item in it
    /// would otherwise ask for it fifteen times at once.
    func isTriedElsewhere(_ slot: QueueSlot) -> Bool {
        guard slot !== current, slot.state == .idle, !slot.holdsData else { return false }
        return allSlots.contains { other in
            guard other !== slot, other.identifier == slot.identifier, !other.isUnavailable else { return false }
            // The answer is on its way, and is kept for the next one who asks
            if slot.video == nil, other.state == .resolving, now - other.loadStarted < 3 { return true }
            guard other.attempts > 0 else { return false }
            let isSame = other.video == nil || slot.isSameVideo(as: other) || (slot.video == nil && other.video?.totalFiles == 1)
            // One that is overdue may be too far away to get its turn
            return isSame && (other.state == .resolving || other.state == .buffering || other.state == .waiting && now < other.retryAt + 1)
        }
    }
}
