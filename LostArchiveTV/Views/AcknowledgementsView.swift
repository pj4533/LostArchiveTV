//
//  AcknowledgementsView.swift
//  LostArchiveTV
//

import SwiftUI

/// The software of others in the app and its licences, from `NOTICE.md`.
struct AcknowledgementsView: View {
    @State private var notice: Acknowledgements?

    var body: some View {
        List {
            if let notice {
                Section { ForEach(notice.introduction) { AcknowledgementText(block: $0) } }
                Section {
                    ForEach(notice.sections) { section in
                        NavigationLink(section.title) { AcknowledgementSectionView(section: section) }
                            .font(section.isInner ? .footnote : .body)
                            .padding(.leading, section.isInner ? 16 : 0)
                    }
                }
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard notice == nil else { return }
            notice = await Task.detached { Acknowledgements.text(in: .main).map { Acknowledgements($0) } }.value
        }
    }
}

private struct AcknowledgementSectionView: View {
    let section: Acknowledgements.Section

    var body: some View {
        // A licence has lines of up to 80 characters, which would break in odd places on an iPhone. So the page moves sideways too, and all
        // of its paragraphs together.
        let isWide = section.blocks.contains(where: \.isVerbatim)
        ScrollView(isWide ? [.vertical, .horizontal] : .vertical) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(section.blocks) { AcknowledgementText(block: $0) }
            }
            .padding()
        }
        .defaultScrollAnchor(.topLeading)
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AcknowledgementText: View {
    let block: Acknowledgements.Block

    var body: some View {
        if block.isVerbatim {
            Text(verbatim: block.text)
                .font(.system(.caption, design: .monospaced))
                .fixedSize()
        } else {
            Text((try? AttributedString(markdown: block.text)) ?? AttributedString(block.text))
                .font(.subheadline)
        }
    }
}
