//
//  PlaybackQueue+Route.swift
//  LostArchiveTV
//
//  An Apple TV cannot reach the server inside this app, so with AirPlay the file itself goes before the ways that play a film
//  from the byte store. A lookup knows that, see `MethodRouter.Settings.hasExternalRoute`. This is for the videos that were looked up
//  before AirPlay was switched on or off.
//

import Foundation

extension PlaybackQueue {
    /// AirPlay has come or gone. It can also be a loudspeaker, which would play the sound of a stored film: the system does not tell the two
    /// apart, and a television without a picture is worse.
    func routeDidChange(isExternal: Bool) {
        routeChanged = now
        rerouting?.cancel()
        // The one on screen first, then the nearest. The rest of the stock and of the way back follows.
        let sides = zip(0..., ahead).map { ($0, $1) } + zip(0..., behind.reversed()).map { ($0, $1) }
        let slots = (current.map { [$0] } ?? []) + sides.sorted { $0.0 < $1.0 }.map(\.1)
        rerouting = Task { [weak self] in await self?.reroute(slots.filter { $0.video != nil }) }
    }

    /// The same for one whose lookup was on its way.
    func followRoute(_ slots: [QueueSlot]) {
        Task { [weak self] in await self?.reroute(slots) }
    }

    /// The lookup has the only table of the ways. Its answers are in memory for nearly all of these.
    private func reroute(_ slots: [QueueSlot]) async {
        for slot in slots {
            guard isRunning, !Task.isCancelled else { return }
            guard !slot.isUnavailable, let name = slot.video?.mp4File.name, slot.sources.contains(where: \.isStored) else { continue }
            var descriptor = slot.descriptor
            descriptor.isRetry = false
            let resolved = try? await resolve(descriptor)
            resolved?.session?.release()
            resolved?.rowLoad?.stop()
            guard !Task.isCancelled else { return }
            guard let resolved, resolved.video.mp4File.name == name, slot.video?.mp4File.name == name, !slot.isUnavailable else { continue }
            takeRoute(slot, resolved.sources, isExternal: configuration.route.hasExternalRoute)
        }
    }

    private func takeRoute(_ slot: QueueSlot, _ sources: [PlaybackSource], isExternal: Bool) {
        guard sources != slot.sources else { return }
        slot.sources = sources
        configuration.inspector.record.noteAddresses(of: slot.identifier, sources)
        // One that waits for its next attempt takes the best one then
        guard let best = nextSource(of: slot), best.way != slot.source?.way, best.isStored != slot.source?.isStored, slot.state != .waiting else { return }
        if isExternal {
            guard !best.isStored else { return }
        } else {
            // On this device both ways are good, and what is loaded or was seen need not load again
            guard slot !== current, !slot.isPrimed, !slot.hadPicture, slot.attempts == 0 else { return }
        }
        change(slot, to: best)
    }
}
