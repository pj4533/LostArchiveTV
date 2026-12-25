import SwiftUI

struct SavedIdentifierOverlay: View {
    var title: String
    var presetName: String?
    @Binding var isVisible: Bool
    var isDuplicate: Bool = false
    
    var body: some View {
        VStack {
            HStack(spacing: 12) {
                Image(systemName: isDuplicate ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundColor(isDuplicate ? .yellow : .green)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(isDuplicate ? "Already in Library" : "Saved to Library")
                        .font(.headline)
                        .foregroundColor(.white)
                    
                    if let presetName = presetName {
                        Text(isDuplicate 
                            ? "Already in preset: \(presetName)" 
                            : "Added to preset: \(presetName)")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.8))
                    }
                    
                    Text(title)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
                
                Spacer()
                
                Button(action: {
                    withAnimation {
                        isVisible = false
                    }
                }) {
                    Image(systemName: "xmark")
                        .foregroundColor(.white.opacity(0.7))
                        .padding(8)
                }
                .accessibilityLabel("Dismiss")
            }
            .padding(16)
            .background(Color.black.opacity(0.8))
            .cornerRadius(12)
            .shadow(radius: 5)
        }
        // It would cover the whole video
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal)
        .onAppear {
            // It is gone before VoiceOver would get to it
            if UIAccessibility.isVoiceOverRunning {
                let text = isDuplicate ? "Already in" : "Saved to"
                AccessibilityNotification.Announcement("\(text) \(presetName ?? "Library")").post()
            }
            // Auto-dismiss after 3 seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                withAnimation {
                    isVisible = false
                }
            }
        }
    }
}

#Preview {
    SavedIdentifierOverlay(
        title: "Example Video Title",
        presetName: "Favorites",
        isVisible: .constant(true)
    )
    .background(Color.gray)
}