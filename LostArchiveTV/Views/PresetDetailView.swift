import SwiftUI

struct PresetDetailView: View {
    @ObservedObject var viewModel: HomeFeedSettingsViewModel
    @Environment(\.presentationMode) var presentationMode
    let presetId: String
    @State private var showDeleteConfirmation = false
    @StateObject private var identifiersViewModel: IdentifiersSettingsViewModel
    @State private var showEditNameAlert = false
    @State private var editingName: String = ""
    /// The name when the alert opened. Another device may change it while the alert is open.
    @State private var nameWhenOpened = ""
    
    private var preset: FeedPreset? {
        viewModel.presets.first { $0.id == presetId }
    }
    
    init(viewModel: HomeFeedSettingsViewModel, preset: FeedPreset) {
        self.viewModel = viewModel
        self.presetId = preset.id
        self._editingName = State(initialValue: preset.name)
        
        // Initialize with the preset reference to show and edit its identifiers
        self._identifiersViewModel = StateObject(
            wrappedValue: IdentifiersSettingsViewModel(preset: preset)
        )
    }
    
    var body: some View {
        List {
            Section(header: Text("Collections")) {
                NavigationLink(destination: CollectionsView(viewModel: viewModel, presetId: presetId)) {
                    HStack {
                        Text("Collection Settings")
                        Spacer()
                        Text("\(preset?.enabledCollections.count ?? 0) selected")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            
            Section(header: Text("Saved Videos")) {
                NavigationLink(destination: IdentifiersView(viewModel: identifiersViewModel)) {
                    HStack {
                        Text("Saved Identifiers")
                        Spacer()
                        Text("\(identifiersViewModel.identifiers.count) saved")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            
            Section {
                Button(role: .destructive, action: {
                    showDeleteConfirmation = true
                }) {
                    HStack {
                        Image(systemName: "trash")
                        Text("Delete Preset")
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle(preset?.name ?? "Preset")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: {
                    showEditNameAlert = true
                    editingName = preset?.name ?? ""
                    nameWhenOpened = editingName
                }) {
                    Text("Rename")
                }
            }
        }
        .onAppear {
            // Ensure identifiers list is up to date
            identifiersViewModel.loadIdentifiers()
            
            // Refresh view model to get latest preset data
            viewModel.loadPresets()
        }
        .onChange(of: preset == nil) { _, isGone in
            // Deleted in another window or on another device
            if isGone { presentationMode.wrappedValue.dismiss() }
        }
        .alert("Delete Preset", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                viewModel.deletePreset(withId: presetId)
                presentationMode.wrappedValue.dismiss()
            }
        } message: {
            Text(ICloudSync.shared?.isOn == true
                 ? "Are you sure you want to delete this preset? It will also be deleted from your other devices. This action cannot be undone."
                 : "Are you sure you want to delete this preset? This action cannot be undone.")
        }
        .alert("Edit Preset Name", isPresented: $showEditNameAlert) {
            TextField("Preset Name", text: $editingName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                savePresetName()
            }
        } message: {
            Text("Enter a new name for this preset:")
        }
    }
    
    private func savePresetName() {
        if let name = Self.newName(typed: editingName, opened: nameWhenOpened, now: preset?.name) {
            viewModel.renamePreset(withId: presetId, to: name)
        }
    }

    /// The name to save, or nil when the user has not changed it. A text that was only left as it was is no rename,
    /// also when another device has renamed the preset in the meantime.
    static func newName(typed: String, opened: String, now: String?) -> String? {
        guard let now, !typed.isEmpty, typed != opened, typed != now else { return nil }
        return typed
    }
}