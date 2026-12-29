//
//  ICloudSync+Start.swift
//  LostArchiveTV
//
//  Turning sync on, for the first time or again. Until the user has seen what is there and has answered, nothing is saved
//  on the device and nothing is written to iCloud.
//

import Foundation

extension ICloudSync {
    func turnOn() {
        guard !isOn, status == .off else { return }
        beginLooking { $0.decideStart() }
    }

    func keepWaiting() {
        beginLooking { $0.lookAgain() }
    }

    /// The account changed, or nothing of the own library is there.
    func checkAccount() {
        guard isOn, case .paused = status else { return }
        beginLooking { $0.lookAgain() }
    }

    /// The user was told to wait for more. It has come, or a part of it.
    func lookAgainIfWaiting() {
        guard !isActive else { return }
        switch offer {
        case .nothingFound: keepWaiting()
        case .ask(let preview) where preview.isIncomplete: keepWaiting()
        case .ask, .looking, .failed, nil: break
        }
    }

    private func lookAgain() {
        // Sync may be on and paused, and its library may be back
        if isOn, let memory, let cloud, !reading(cloud).mine(Set(memory.libraries)).isEmpty {
            offer = nil
            cycle(.checkAccount)
        } else {
            decideStart()
        }
    }

    /// Closes the question. What was asked while sync is on stays open until it is answered.
    func cancelOffer() {
        looking?.cancel()
        hasNewNumbers = false
        if isActive {
            if case .ask = offer { return }
            guard offer != nil else { return }
            // Finds the question again
            offer = nil
            return cycle(.timer)
        }
        offer = nil
        if !isOn { disconnect() }
    }

    /// Reads until everything that can be seen is complete, for a limited time. The store never says that it has all.
    private func beginLooking(then finish: @escaping @MainActor (ICloudSync) -> Void) {
        looking?.cancel()
        hasNewNumbers = false
        notice = nil
        guard let cloud = connect() else {
            offer = .failed(.unavailable)
            return
        }
        cloud.synchronize()
        offer = .looking
        lastNotice = .now
        sawInitialDownload = false
        looking = Task { [weak self, timing] in
            var end = ContinuousClock.now + .seconds(timing.look)
            var mayExtend = true
            while !Task.isCancelled, ContinuousClock.now < end {
                guard let self else { return }
                if self.sawInitialDownload, mayExtend {
                    end = .now + .seconds(timing.look)
                    mayExtend = false
                }
                let reading = self.reading(cloud)
                let sets = Array(reading.sets.values)
                let isAllThere = !sets.isEmpty && !SyncStart.isIncomplete(sets, in: reading)
                if isAllThere || reading.needsNewerApp, ContinuousClock.now - self.lastNotice >= .seconds(timing.lookQuiet) { break }
                try? await Task.sleep(for: .seconds(timing.lookQuiet / 4))
            }
            guard !Task.isCancelled, let self else { return }
            finish(self)
        }
    }

    // MARK: - Deciding

    /// Everything that a start is worked out from, read at one moment
    private struct Found {
        var reading: CloudReading
        var sets: [DeviceSet]
        var device = SyncKey.newDevice()
    }

    private func find() -> Found? {
        guard let cloud else { return nil }
        let reading = reading(cloud)
        return Found(reading: reading, sets: reading.sets.values.sorted { $0.device < $1.device })
    }

    private func decision(about found: Found) -> SyncDecision {
        SyncStart.decide(lists: lists, sets: found.sets, mine: SyncState(), isFirst: true, reading: found.reading,
                         alfWasDeleted: preferences.alfWasDeleted, knownNames: memory?.namesWhenOff ?? [:], device: found.device,
                         now: now())
    }

    private func decideStart() {
        guard let found = find() else { return }
        switch decision(about: found) {
        case .nothingFound: offer = .nothingFound
        case .needsNewerApp: offer = .failed(.needsNewerApp)
        case .same(let outcome): start(outcome, found, choice: nil, notice: "Already the same as in iCloud.")
        case .takeCloud(let outcome): start(outcome, found, choice: nil, notice: SyncTexts.done(outcome.here))
        case .ask(let preview): offer = .ask(preview)
        }
    }

    /// Nothing was found, and the user wants to begin with this device.
    func startWithThisDevice() {
        guard !isActive, case .nothingFound = offer, let found = find() else { return }
        // Something may have come in the meantime
        guard found.sets.isEmpty, !found.reading.needsNewerApp else { return decideStart() }
        let outcome = SyncStart.apply(.merge, lists: lists, cloud: SyncState(), mine: SyncState(), isFirst: true, seeds: .keep,
                                      alfWasDeleted: preferences.alfWasDeleted, device: found.device, now: now())
        start(outcome, found, choice: nil, notice: SyncTexts.started(outcome.lists.counts, kind: kind))
    }

    /// - Parameter basis: That of the numbers that the user has seen
    func choose(_ choice: SyncChoice, basis: Data) {
        if isActive { return answerForeign(choice, basis: basis) }
        guard case .ask = offer, let found = find() else { return }

        let decision = decision(about: found)
        guard case .ask(let preview) = decision, preview.basis == basis, let outcome = preview.outcomes[choice] else {
            hasNewNumbers = true
            return decideStart()
        }
        start(outcome, found, choice: choice, notice: SyncTexts.done(choice, outcome, kind: kind))
    }

    // MARK: - Carrying it out

    private func start(_ outcome: SyncOutcome, _ found: Found, choice: SyncChoice?, notice: String) {
        let new = SyncMemory(turningOn: outcome, after: memory, device: found.device, vendor: vendor(), joining: found.sets,
                             reset: found.reading.reset, now: now())
        let pages = new.pages(besides: found.reading, kind: kind, now: now())
        // Otherwise old sets could fill iCloud for good: they are normally deleted while sync is on
        let outdated = fits(pages, of: new) ? [] : new.outdatedByNextPages(in: found.reading)
        let old = lists
        do {
            guard fits(pages, of: new, without: outdated) else { throw Failure.noRoom }
            let isFirst = !files.copies().contains { $0.kind == .first }
            try keepCopy(isFirst ? .first : .choice, reason: SyncTexts.Reason.before(choice, kind: kind))
            if choice == .useDevice { try keepCopy(of: found.sets) }
            try saveLists(outcome.lists, state: outcome.state)
            guard save(new) else { throw Failure.notSaved }
        } catch {
            // The user is told that nothing was changed
            try? saveLists(old, state: SyncState())
            logger.error("Sync was not turned on: \(String(describing: error))")
            offer = .failed(error as? Failure ?? .notSaved)
            return
        }
        logger.info("Sync is on, with \(found.sets.count) sets found")
        hasCycled = true
        hasNewNumbers = false
        offer = nil
        status = .on
        write(pages, of: new, isUrgent: true, replacing: outdated)
        showStatus()
        self.notice = notice
        showOthers(in: found.reading, of: new)
    }
}
