import SwiftUI

struct SearchFilterView: View {
    @Binding var filter: SearchFilter
    /// Applied when the sheet closes, so that typing a year does not start a search for every digit
    @State private var draft: SearchFilter
    @State private var startYear: String
    @State private var endYear: String
    @Environment(\.dismiss) private var dismiss
    
    init(filter: Binding<SearchFilter>) {
        _filter = filter
        _draft = State(initialValue: filter.wrappedValue)
        _startYear = State(initialValue: filter.wrappedValue.startYear.map(String.init) ?? "")
        _endYear = State(initialValue: filter.wrappedValue.endYear.map(String.init) ?? "")
    }
    
    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack {
                        TextField("From", text: $startYear)
                            .keyboardType(.numberPad)
                            .onChange(of: startYear) { _, newValue in
                                draft.startYear = year(from: newValue)
                            }
                        
                        Text("to")
                        
                        TextField("To", text: $endYear)
                            .keyboardType(.numberPad)
                            .onChange(of: endYear) { _, newValue in
                                draft.endYear = year(from: newValue)
                            }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    
                    Toggle("Include Videos With No Year", isOn: $draft.includesUndated)
                } header: {
                    Text("Year Range")
                } footer: {
                    Text("Many videos have no year. A year range hides them unless you include them.")
                }
                
                Button("Reset Filters") {
                    draft = SearchFilter()
                    startYear = ""
                    endYear = ""
                }
                .foregroundColor(.red)
            }
            .navigationTitle("Search Filters")
            .navigationBarItems(
                trailing: Button("Done") {
                    dismiss()
                }
            )
        }
        .onDisappear {
            if filter != draft {
                filter = draft
            }
        }
    }
    
    private func year(from text: String) -> Int? {
        Int(text).flatMap { $0 > 0 ? $0 : nil }
    }
}
