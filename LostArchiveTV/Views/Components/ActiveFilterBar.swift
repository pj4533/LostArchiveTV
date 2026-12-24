import SwiftUI

/// Shows that a year filter is limiting the results, with a button to clear it. Empty without a filter.
struct ActiveFilterBar: View {
    @Binding var filter: SearchFilter
    
    var body: some View {
        if let years = filter.yearsDescription {
            HStack {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundColor(.white)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(years)
                        .font(.subheadline)
                        .foregroundColor(.white)
                    Text(filter.includesUndated ? "Including videos with no year" : "Videos with no year are hidden")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                Button {
                    filter = SearchFilter()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.gray)
                        .padding(8)
                }
                .accessibilityLabel("Clear filter")
            }
            .padding(.leading, 8)
            .padding(.vertical, 4)
            .background(Color.gray.opacity(0.2))
            .cornerRadius(10)
            .padding(.horizontal)
        }
    }
}
