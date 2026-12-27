//
//  Acknowledgements.swift
//  LostArchiveTV
//

import Foundation

/// `NOTICE.md`: which software of others is in the app, and its licences word for word.
struct Acknowledgements {
    struct Section: Identifiable {
        let id: Int
        let title: String
        /// A licence inside the part above it.
        let isInner: Bool
        fileprivate(set) var blocks: [Block] = []
    }

    struct Block: Identifiable {
        let id: Int
        let text: String
        /// Text of a licence, with the line breaks and spaces it was written with.
        let isVerbatim: Bool
    }

    /// What comes before the first section.
    private(set) var introduction: [Block] = []
    private(set) var sections: [Section] = []

    static func text(in bundle: Bundle) -> String? {
        bundle.url(forResource: "NOTICE", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Only the few forms that `NOTICE.md` uses. A block is one paragraph, because a whole licence is too much for one text on screen.
    init(_ text: String) {
        var isVerbatim = false, lines: [String] = [], count = 0
        func finish(_ result: inout Acknowledgements) {
            defer { lines = [] }
            guard !lines.isEmpty else { return }
            let block = Block(id: count, text: lines.joined(separator: isVerbatim ? "\n" : " "), isVerbatim: isVerbatim)
            count += 1
            if result.sections.isEmpty {
                result.introduction.append(block)
            } else {
                result.sections[result.sections.count - 1].blocks.append(block)
            }
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                finish(&self)
                isVerbatim.toggle()
            } else if line.allSatisfy(\.isWhitespace) {
                finish(&self)
            } else if isVerbatim {
                lines.append(line)
            } else if line.hasPrefix("#") {
                finish(&self)
                let level = line.prefix { $0 == "#" }.count
                guard level > 1 else { continue }
                sections.append(Section(id: sections.count, title: line.dropFirst(level).trimmingCharacters(in: .whitespaces), isInner: level > 2))
            } else if line.hasPrefix("- ") {
                finish(&self)
                lines = ["\u{2022} " + line.dropFirst(2)]
            } else {
                lines.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        finish(&self)
    }
}
