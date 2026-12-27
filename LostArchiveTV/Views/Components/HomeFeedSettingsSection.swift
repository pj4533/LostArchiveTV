import SwiftUI
import OSLog
import Mixpanel

struct HomeFeedSettingsSection: View {
    @ObservedObject var viewModel: HomeFeedSettingsViewModel
    @State private var showingNewPresetAlert = false
    @State private var newPresetName = ""
    @State private var useDefault: Bool
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "HomeFeedSettings")
    
    init(viewModel: HomeFeedSettingsViewModel) {
        self.viewModel = viewModel
        // Initialize from the saved setting
        self._useDefault = State(initialValue: viewModel.savedUseDefaultCollections)
    }
    
    var body: some View {
        // Default Collections Toggle Section
        Section {
            Toggle("Use Default", isOn: $useDefault)
                .onChange(of: useDefault) { _, newValue in
                    // Track the toggle event
                    Mixpanel.mainInstance().track(event: "Toggle Feed Default", properties: [
                        "enabled": newValue
                    ])
                    
                    viewModel.saveUseDefaultCollections(newValue)
                    
                    logger.debug("Use Default toggled to \(newValue) and saved")
                }
        } header: {
            Text("Home Feed")
        } footer: {
            if viewModel.useDefaultCollections {
                Text("The app will automatically prioritize preferred collections for better content quality.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        
        // Feed Presets Section
        Section {
            ForEach(viewModel.presets) { preset in
                // Simple row for unselected presets - just shows name, tapping selects it
                if !preset.isSelected {
                    HStack {
                        Text(preset.name)
                            .foregroundColor(useDefault ? .gray : .primary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !useDefault {
                            // Use viewModel method to handle preset selection
                            // This ensures proper state management and synchronization
                            viewModel.selectPreset(withId: preset.id)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                } 
                // Navigation link for selected preset - shows name, checkmark, and caret
                else {
                    NavigationLink(destination: PresetDetailView(viewModel: viewModel, preset: preset)) {
                        HStack {
                            Text(preset.name)
                                .foregroundColor(useDefault ? .gray : .primary)
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(useDefault ? .gray : .blue)
                        }
                    }
                    .disabled(useDefault)
                }
            }
            
            // Add New Preset row
            HStack {
                Image(systemName: "plus.circle.fill")
                    .foregroundColor(useDefault ? .gray : .blue)
                Text("Add New Preset")
                    .foregroundColor(useDefault ? .gray : .primary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if !useDefault {
                    showingNewPresetAlert = true
                    newPresetName = ""
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .disabled(useDefault)
        } header: {
            Text("Feed Presets")
        } footer: {
            Text("When custom settings are used, videos are selected from your enabled collections or saved identifiers.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .disabled(useDefault)
        .opacity(useDefault ? 0.6 : 1.0)
        .onAppear {
            // Read the saved value to stay in sync
            useDefault = viewModel.savedUseDefaultCollections
            // Ensure viewModel is in sync
            viewModel.useDefaultCollections = useDefault
            // Load presets
            viewModel.loadPresets()
            
            logger.debug("On appear - useDefault: \(useDefault), viewModel.useDefaultCollections: \(viewModel.useDefaultCollections)")
        }
        .alert("New Preset", isPresented: $showingNewPresetAlert) {
            TextField("Preset Name", text: $newPresetName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if !newPresetName.isEmpty {
                    viewModel.createNewPreset(name: newPresetName)
                }
            }
        } message: {
            Text("Enter a name for your new preset:")
        }
    }
}