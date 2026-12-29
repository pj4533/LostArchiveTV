import SwiftUI

struct SettingsButton: View {
    var action: () -> Void
    var disabled: Bool
    
    var body: some View {
        let button = PlayerButton.system(
            "gearshape.fill",
            action: action,
            disabled: disabled
        )
        .accessibilityLabel("Settings")
        
        if let sync = ICloudSync.shared {
            button.modifier(SyncAttentionMark(sync: sync))
        } else {
            button
        }
    }
}

/// A small mark while sync waits for an answer that only the user can give. It hides with the button.
struct SyncAttentionMark: ViewModifier {
    @ObservedObject var sync: ICloudSync
    
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if sync.needsAttention {
                    SyncDot()
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityValue(sync.needsAttention ? "iCloud Sync needs your attention" : "")
    }
}

struct SyncDot: View {
    var body: some View {
        Circle()
            .fill(.orange)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}
