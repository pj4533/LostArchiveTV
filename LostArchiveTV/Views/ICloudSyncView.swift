//
//  ICloudSyncView.swift
//  LostArchiveTV
//

import SwiftUI

/// The row in Settings.
struct ICloudSyncSection: View {
    @ObservedObject var sync: ICloudSync

    var body: some View {
        Section {
            NavigationLink {
                ICloudSyncView(sync: sync)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "icloud")
                        .foregroundColor(.blue)
                        .frame(width: 28, height: 28)
                        .background(Color.blue.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                    // Below each other when the text is large: side by side, "iCloud" was broken in the middle
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            Text("iCloud Sync")
                            Spacer()
                            state
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("iCloud Sync")
                            state
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var state: some View {
        HStack(spacing: 12) {
            if sync.needsAttention { SyncDot() }
            Text(SyncTexts.short(sync.status))
                .foregroundColor(.secondary)
        }
    }
}

/// Turning sync on and off, how it is going, and the copies from before changes.
struct ICloudSyncView: View {
    @ObservedObject var sync: ICloudSync
    @State private var showsOffer = false
    @State private var copyToPutBack: SyncCopy?
    @State private var putBackResult: PutBackResult?
    /// The removal that is being confirmed, with the numbers that are on screen
    @State private var removalToConfirm: SyncHold?

    private enum PutBackResult {
        case done, failed
    }

    private var isAsking: Bool { sync.offer != nil }

    var body: some View {
        List {
            Section {
                Toggle("iCloud Sync", isOn: Binding(
                    get: { sync.status != .off || isAsking },
                    set: { isOn in
                        if isOn {
                            sync.turnOn()
                            showsOffer = true
                        } else if sync.status == .off {
                            sync.cancelOffer()
                        } else {
                            sync.turnOff()
                        }
                    }
                ))
            } footer: {
                Text("Keeps your feed presets and favorites the same on your iPhone and iPad. They are stored in your iCloud. Which preset is playing is chosen on each device.")
            }

            if let hold = sync.hold { holdSection(hold) }
            if sync.status != .off { statusSection } else if let notice = sync.notice { Section { Text(notice) } }
            if !sync.copies.isEmpty { copiesSection }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("iCloud Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            sync.loadCopies()
            // The system builds this screen again when the text size changes, also while it is asking
            if sync.status == .choose || isAsking { showsOffer = true }
        }
        .onChange(of: sync.status) { _, status in
            if status == .choose { showsOffer = true }
        }
        .onChange(of: isAsking) { _, isAsking in
            if !isAsking { showsOffer = false }
        }
        .sheet(isPresented: Binding(get: { showsOffer && isAsking }, set: { showsOffer = $0 }), onDismiss: sync.cancelOffer) {
            SyncChoiceView(sync: sync)
        }
        .alert("Put Back This Copy?", isPresented: Binding(
            get: { copyToPutBack != nil }, set: { if !$0 { copyToPutBack = nil } }
        ), presenting: copyToPutBack) { copy in
            Button("Cancel", role: .cancel) {}
            Button("Put Back", role: .destructive) {
                do {
                    try sync.putBack(copy)
                    putBackResult = .done
                } catch {
                    putBackResult = .failed
                }
            }
        } message: { copy in
            Text("The presets and favorites on this \(sync.kind) are replaced by \(SyncTexts.counts(copy.counts)). What you have now is kept as another copy. iCloud Sync turns off, so nothing changes on your other devices.")
        }
        // The list may be scrolled down to the copies, where the notice can't be seen
        .alert(putBackResult == .failed ? "The Copy Could Not Be Put Back" : "The Copy Was Put Back", isPresented: Binding(
            get: { putBackResult != nil }, set: { if !$0 { putBackResult = nil } }
        ), presenting: putBackResult) { _ in
            Button("OK") {}
        } message: { result in
            Text(result == .done ? "iCloud Sync is off. You can turn it on again above."
                : "Nothing was changed. Check that this \(sync.kind) has free space.")
        }
        .alert("Remove Here Too?", isPresented: Binding(
            get: { removalToConfirm != nil }, set: { if !$0 { removalToConfirm = nil } }
        ), presenting: removalToConfirm) { asked in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                // More may have arrived. Then the new numbers are on screen.
                if sync.hold == asked { sync.answerHold(remove: true) }
            }
        } message: { Text(SyncTexts.confirmation($0, kind: sync.kind)) }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            if let explanation = SyncTexts.explanation(sync.status, kind: sync.kind) {
                Label(explanation, systemImage: "exclamationmark.triangle")
            }
            if let notice = sync.notice { Text(notice) }
            if sync.status == .on, sync.others.isEmpty { Text(SyncTexts.alone(kind: sync.kind)) }

            LabeledContent("On this \(sync.kind)", value: SyncTexts.counts(sync.lists.counts))
            ForEach(sync.others) { other in
                LabeledContent("On your \(other.kind)") {
                    Text("Last change \(Self.date(other.written))")
                }
            }

            switch sync.status {
            case .choose:
                Button("Choose What to Keep") { showsOffer = true }
            case .paused(.waiting), .paused(.account):
                Button("Check iCloud") {
                    sync.checkAccount()
                    showsOffer = true
                }
            case .paused(.unexplainedLoss), .paused(.copyMissing), .paused(.needsNewerApp), .noRoom, .unavailable:
                Button("Try Again") { sync.syncNow() }
            case .on:
                Button("Sync Now") { sync.syncNow() }
            case .off, .held, .paused(.memoryUnreadable):
                EmptyView()
            }
        } header: {
            Text("Status")
        } footer: {
            if sync.status == .on {
                Text("Changes usually arrive on your other devices within a few minutes.")
            }
        }
    }

    private func holdSection(_ hold: SyncHold) -> some View {
        Section {
            Text(SyncTexts.hold(hold, kind: sync.kind))
            Button("Keep Them") { sync.answerHold(remove: false) }
            Button("Remove Here Too", role: .destructive) { removalToConfirm = hold }
        } header: {
            Text("Your Choice")
        }
    }

    private var copiesSection: some View {
        Section {
            ForEach(sync.copies) { copy in
                Button { copyToPutBack = copy } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.date(copy.made))
                            .foregroundColor(.primary)
                        Text("\(SyncTexts.counts(copy.counts)), \(copy.reason)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .accessibilityHint("Puts this copy back")
                .swipeActions {
                    Button("Delete", role: .destructive) { sync.delete(copy) }
                }
            }
        } header: {
            Text("Copies on This \(sync.kind)")
        } footer: {
            Text("Made before sync changes something. Tap one to put it back.")
        }
    }

    private static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
