//
//  TextCleaningService.swift
//  LostArchiveTV
//

import Foundation

/// Turns Internet Archive descriptions, which are often HTML fragments, into plain text for display.
///
/// A single hand-written pass over the text: no `NSAttributedString` HTML import (main-thread only
/// and far too slow for feed cells) and no regular expressions.
enum TextCleaningService {

    /// Strips tags, decodes entities, removes invisible characters and normalizes whitespace.
    ///
    /// Block-level tags (`<p>`, `<br>`, `<div>`, `<li>`, ...) become line breaks. Spaces collapse
    /// within a line, blank lines collapse to a single line break, and the result is trimmed.
    static func clean(_ text: String) -> String {
        normalizeWhitespace(decodeEntities(stripTags(text)))
    }

    // MARK: - Tags

    /// Tags that start a new line when removed.
    private static let lineBreakTags: Set<String> = [
        "br", "p", "div", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "hr",
        "h1", "h2", "h3", "h4", "h5", "h6",
    ]

    /// Elements whose content is not readable text.
    private static let skippedContentTags: Set<String> = ["script", "style"]

    private static func stripTags(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0

        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "<", let tagEnd = endOfTag(in: scalars, from: index) else {
                output.append(scalar)
                index += 1
                continue
            }

            let name = tagName(in: scalars, from: index + 1, to: tagEnd)
            let isClosing = scalars[index + 1] == "/"
            index = tagEnd + 1

            if lineBreakTags.contains(name) {
                output.append("\n")
            } else if !isClosing, skippedContentTags.contains(name) {
                index = endOfElement(named: name, in: scalars, from: index)
            }
        }
        return String(output)
    }

    /// Index of the `>` closing a tag, comment or doctype that starts at `start`, or nil when the `<` is plain text
    /// ("a < b") or unterminated.
    private static func endOfTag(in scalars: [Unicode.Scalar], from start: Int) -> Int? {
        let next = start + 1
        guard next < scalars.count else { return nil }
        let first = scalars[next]

        if first == "!", hasPrefix("!--", in: scalars, at: next) {
            // Comments end at "-->" and may contain ">".
            var index = next + 3
            while index + 2 < scalars.count {
                if scalars[index] == "-", scalars[index + 1] == "-", scalars[index + 2] == ">" {
                    return index + 2
                }
                index += 1
            }
            return nil
        }

        guard first == "/" || first == "!" || first.properties.isAlphabetic else { return nil }
        var index = next
        while index < scalars.count {
            if scalars[index] == ">" { return index }
            if scalars[index] == "<" { return nil }
            index += 1
        }
        return nil
    }

    /// Lowercased tag name, e.g. "br" for `<BR/>` and "p" for `</p>`.
    private static func tagName(in scalars: [Unicode.Scalar], from start: Int, to end: Int) -> String {
        var name = String.UnicodeScalarView()
        var index = start
        if index < end, scalars[index] == "/" { index += 1 }
        while index < end, scalars[index].properties.isAlphabetic || ("0"..."9").contains(scalars[index]) {
            name.append(scalars[index])
            index += 1
        }
        return String(name).lowercased()
    }

    /// Index just past `</name ...>`, or the end of the text when the element is never closed.
    private static func endOfElement(named name: String, in scalars: [Unicode.Scalar], from start: Int) -> Int {
        var index = start
        while index < scalars.count {
            if scalars[index] == "<",
               index + 1 < scalars.count, scalars[index + 1] == "/",
               let tagEnd = endOfTag(in: scalars, from: index),
               tagName(in: scalars, from: index + 1, to: tagEnd) == name {
                return tagEnd + 1
            }
            index += 1
        }
        return scalars.count
    }

    private static func hasPrefix(_ prefix: String, in scalars: [Unicode.Scalar], at start: Int) -> Bool {
        var index = start
        for scalar in prefix.unicodeScalars {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
        }
        return true
    }

    // MARK: - Entities

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
        "laquo": "\u{00AB}", "raquo": "\u{00BB}", "bull": "\u{2022}", "middot": "\u{00B7}",
        "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}", "deg": "\u{00B0}",
        "frac12": "\u{00BD}", "frac14": "\u{00BC}", "frac34": "\u{00BE}", "times": "\u{00D7}",
        "eacute": "\u{00E9}", "egrave": "\u{00E8}", "aacute": "\u{00E1}", "agrave": "\u{00E0}",
        "iacute": "\u{00ED}", "oacute": "\u{00F3}", "uacute": "\u{00FA}", "ntilde": "\u{00F1}",
        "ccedil": "\u{00E7}", "auml": "\u{00E4}", "ouml": "\u{00F6}", "uuml": "\u{00FC}", "szlig": "\u{00DF}",
    ]

    /// Longest entity body considered, e.g. "#x1F600" or "frac12".
    private static let maxEntityLength = 10

    /// Decodes `&name;`, `&#NNN;` and `&#xHH;` in one pass, so `&amp;lt;` becomes the text `&lt;`.
    /// Unknown or malformed entities are left as they are.
    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0

        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "&",
               let semicolon = scalars[(index + 1)...].prefix(maxEntityLength + 1).firstIndex(of: ";"),
               let decoded = decodeEntity(String(String.UnicodeScalarView(scalars[(index + 1)..<semicolon]))) {
                output.append(contentsOf: decoded.unicodeScalars)
                index = semicolon + 1
            } else {
                output.append(scalar)
                index += 1
            }
        }
        return String(output)
    }

    private static func decodeEntity(_ body: String) -> String? {
        guard body.hasPrefix("#") else { return namedEntities[body] }
        let number = body.dropFirst()
        let value: UInt32?
        if number.first == "x" || number.first == "X" {
            value = UInt32(number.dropFirst(), radix: 16)
        } else {
            value = UInt32(number, radix: 10)
        }
        guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
        return String(scalar)
    }

    // MARK: - Whitespace

    /// Characters that render as nothing: zero-width space/joiners, word joiner, byte order mark, soft hyphen.
    private static let invisibleScalars: Set<Unicode.Scalar> = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{00AD}"]

    private static func normalizeWhitespace(_ text: String) -> String {
        var lines: [String] = []
        var line = String.UnicodeScalarView()
        var pendingSpace = false

        func endLine() {
            if !line.isEmpty { lines.append(String(line)) }
            line = String.UnicodeScalarView()
            pendingSpace = false
        }

        for scalar in text.unicodeScalars {
            if invisibleScalars.contains(scalar) { continue }
            if scalar == "\n" || scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                endLine()
            } else if scalar.properties.isWhitespace {
                pendingSpace = !line.isEmpty
            } else {
                if pendingSpace { line.append(" ") }
                pendingSpace = false
                line.append(scalar)
            }
        }
        endLine()
        return lines.joined(separator: "\n")
    }
}
