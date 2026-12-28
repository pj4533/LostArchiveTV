//
//  SyncChoiceView.swift
//  LostArchiveTV
//

import SwiftUI

extension SyncPreview {
    /// What the user can pick from. A choice that takes nothing away is the same as merging.
    var offered: [SyncChoice] {
        SyncChoice.allCases.filter { choice in
            guard let outcome = outcomes[choice] else { return false }
            switch choice {
            case .merge: return true
            case .useCloud: return outcome.here.removesSomething
            case .useDevice: return outcome.elsewhere.removesSomething
            }
        }
    }
}

/// What was found in iCloud, and what to do with it. Nothing changes before the user has answered here.
struct SyncChoiceView: View {
    @ObservedObject var sync: ICloudSync
    @Environment(\.dismiss) private var dismiss
    @State private var choice = SyncChoice.merge
    /// The replacing choice that is being confirmed, with the numbers that are on screen
    @State private var confirmation: Confirmation?

    private struct Confirmation {
        let choice: SyncChoice
        let basis: Data
        let text: String
    }

    var body: some View {
        NavigationStack {
            Group {
                switch sync.offer {
                case .looking, nil: looking
                case .nothingFound: nothingFound
                case .ask(let preview) where preview.isIncomplete: incomplete(preview)
                case .ask(let preview): question(preview)
                case .failed(let failure):
                    message("icloud.slash", "Sync Could Not Go On", SyncTexts.failure(failure, kind: sync.kind)) {
                        prominent("OK") { dismiss() }
                    }
                }
            }
            .navigationTitle("iCloud Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sync.isActive ? "Later" : "Cancel") { dismiss() }
                }
            }
        }
        .alert(confirmation?.choice == .useCloud ? "Replace on This \(sync.kind)?" : "Replace in iCloud?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { asked in
            Button("Cancel", role: .cancel) {}
            Button(asked.choice == .useCloud ? "Replace on This \(sync.kind)" : "Replace in iCloud", role: .destructive) {
                sync.choose(asked.choice, basis: asked.basis)
            }
        } message: { Text($0.text) }
    }

    // MARK: - Without a question

    private var looking: some View {
        message(nil, "Looking in iCloud…", "Nothing changes until you have seen what is there.") { EmptyView() }
    }

    private var nothingFound: some View {
        message("icloud", "Nothing Found in iCloud Yet",
                "If another device of yours already syncs, wait a little: this can take a few minutes. Check that this \(sync.kind) is signed in to iCloud.\n\nIf something arrives later, you will be asked. Nothing is overwritten.") {
            prominent("Start With This \(sync.kind)") { sync.startWithThisDevice() }
            Button("Keep Waiting") { sync.keepWaiting() }
        }
    }

    private func incomplete(_ preview: SyncPreview) -> some View {
        message("icloud.and.arrow.down", "Still Loading From iCloud",
                "So far there are \(SyncTexts.counts(preview.cloud)). If you merge now, a preset that is on both devices can appear twice. Nothing is removed.") {
            prominent("Keep Waiting") { sync.keepWaiting() }
            Button("Merge What Is Here") { sync.choose(.merge, basis: preview.basis) }
        }
    }

    private func message(_ image: String?, _ title: String, _ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if let image {
                    Image(systemName: image)
                        .font(.system(size: 44))
                        .foregroundColor(.blue)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                        .controlSize(.large)
                }
                Text(title)
                    .font(.title3.bold())
                Text(text)
                    .foregroundColor(.secondary)
                VStack(spacing: 16) { buttons() }
                    .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func prominent(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    // MARK: - The question

    private func question(_ preview: SyncPreview) -> some View {
        // New numbers can take a choice away
        let choice = preview.offered.contains(choice) ? choice : .merge
        return List {
            Section {
                LabeledContent("This \(sync.kind)", value: SyncTexts.counts(preview.here))
                LabeledContent("iCloud", value: SyncTexts.counts(preview.cloud))
            } header: {
                if sync.hasNewNumbers {
                    Text("Something changed while you were looking. These are the new numbers.")
                        .textCase(nil)
                        .foregroundColor(.orange)
                }
            }

            Section {
                ForEach(preview.offered, id: \.self) { offered in
                    if let outcome = preview.outcomes[offered] {
                        row(offered, isChosen: offered == choice,
                            effect: SyncTexts.effect(offered, of: outcome, in: preview, kind: sync.kind))
                    }
                }
            } header: {
                Text("Choose What to Keep")
            }

            if let outcome = preview.outcomes[choice] { changes(outcome) }
        }
        .safeAreaInset(edge: .bottom) {
            prominent(SyncTexts.title(choice, kind: sync.kind)) { answer(choice, preview) }
                .frame(maxWidth: 420)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
    }

    @ViewBuilder
    private func title(of offered: SyncChoice) -> some View {
        Text(SyncTexts.title(offered, kind: sync.kind))
            .font(.headline)
            .foregroundColor(.primary)
        if offered == .merge {
            Text("Recommended")
                .font(.caption)
                .foregroundColor(.green)
        }
    }

    private func row(_ offered: SyncChoice, isChosen: Bool, effect: String) -> some View {
        Button { choice = offered } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isChosen ? .blue : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    // Below each other when the text is large
                    ViewThatFits(in: .horizontal) {
                        HStack { title(of: offered) }
                        VStack(alignment: .leading, spacing: 2) { title(of: offered) }
                    }
                    Text(effect)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func changes(_ outcome: SyncOutcome) -> some View {
        Section {
            DisclosureGroup("See What Changes") {
                changes("On this \(sync.kind)", outcome.here)
                changes("In iCloud", outcome.elsewhere)
            }
        }
    }

    @ViewBuilder
    private func changes(_ place: String, _ changes: SyncChanges) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(place)
                .font(.headline)
            if changes.isEmpty {
                Text("Nothing changes.")
            }
            line("Presets added", changes.presetsAdded)
            line("Presets removed", changes.presetsRemoved)
            line("Presets joined", changes.presetsJoined)
            line("Presets changed", changes.presetsChanged)
            line("Favorites added", changes.favoritesAdded)
            line("Favorites removed", changes.favoritesRemoved)
            line("Videos added to presets", changes.videosAdded)
            line("Videos removed from presets", changes.videosRemoved)
            line("Collections added to presets", changes.collectionsAdded)
            line("Collections removed from presets", changes.collectionsRemoved)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func line(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty { Text("\(title): \(names.joined(separator: ", "))") }
    }

    @ViewBuilder
    private func line(_ title: String, _ count: Int) -> some View {
        if count > 0 { Text("\(title): \(count)") }
    }

    private func answer(_ choice: SyncChoice, _ preview: SyncPreview) {
        guard choice != .merge, let outcome = preview.outcomes[choice] else {
            return sync.choose(choice, basis: preview.basis)
        }
        confirmation = Confirmation(choice: choice, basis: preview.basis,
                                    text: SyncTexts.confirmation(choice, of: outcome, in: preview, kind: sync.kind))
    }
}
