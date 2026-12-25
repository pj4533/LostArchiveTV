//
//  DisplayText.swift
//  LostArchiveTV
//

import Foundation

/// Turns the titles and descriptions of the Internet Archive into plain text.
///
/// Uploaders write descriptions in HTML, plain text or a mix of both. The search index also holds lists that were
/// stored as text, such as `['First note', 'Second note']`.
enum DisplayText {
    /// Views show a few lines. Some descriptions are whole books, and cleaning those would take too long.
    private static let limit = 6_000

    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()

    /// Plain text with its line breaks. The result is remembered, because views ask for it again and again.
    static func clean(_ raw: String) -> String {
        if let known = cache.object(forKey: raw as NSString) { return known as String }
        let text = make(raw)
        cache.setObject(text as NSString, forKey: raw as NSString)
        return text
    }

    /// The same on a single line, or nil if there is nothing to read in it.
    static func title(_ raw: String) -> String? {
        let text = clean(raw)
        guard !text.isEmpty else { return nil }
        return text.contains("\n") ? text.replacingOccurrences(of: "\n", with: " ") : text
    }

    // MARK: - Cleaning

    static func make(_ raw: String) -> String {
        var text = Array((listItems(raw)?.joined(separator: "\n") ?? raw).unicodeScalars.prefix(limit))
        // Some items hold HTML that was escaped once more, so tags can appear only after the first pass
        for _ in 0..<2 where text.contains(where: { $0 == "<" || $0 == "&" }) {
            text = decodingEntities(removingTags(text))
        }
        return normalizingSpace(text)
    }

    /// The items of a list that was stored in the notation of Python, or nil for any other text.
    private static func listItems(_ raw: String) -> [String]? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["['", "[\""].contains(where: text.hasPrefix), ["']", "\"]"].contains(where: text.hasSuffix) else { return nil }
        var items: [String] = []
        var item = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var isEscaped = false
        for scalar in text.unicodeScalars.dropFirst().dropLast() {
            if isEscaped {
                item.append(["n": "\n", "r": "\n", "t": " "][scalar] ?? scalar)
                isEscaped = false
            } else if let open = quote {
                switch scalar {
                case "\\": isEscaped = true
                case open:
                    items.append(String(item))
                    item = .init()
                    quote = nil
                default: item.append(scalar)
                }
            } else if scalar == "'" || scalar == "\"" {
                quote = scalar
            } else if scalar != ",", !scalar.properties.isWhitespace {
                return nil // Not a list after all
            }
        }
        return quote == nil ? items : nil
    }

    // MARK: - Tags

    private static let breakingTags: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "center", "dd", "div", "dl", "dt", "figcaption", "figure",
        "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre", "section",
        "table", "tr", "ul",
    ]
    private static let otherTags: Set<String> = [
        "a", "abbr", "acronym", "audio", "b", "base", "bdi", "bdo", "big", "body", "button", "caption", "cite", "code",
        "col", "colgroup", "del", "details", "em", "embed", "font", "head", "html", "i", "iframe", "img", "input", "ins",
        "kbd", "label", "link", "mark", "meta", "nobr", "noscript", "o:p", "object", "option", "param", "picture", "q",
        "s", "samp", "select", "small", "source", "span", "strike", "strong", "sub", "summary", "sup", "svg", "tbody",
        "tfoot", "thead", "time", "tt", "u", "var", "video", "wbr",
    ]

    private static func removingTags(_ text: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(text.count)
        var index = 0
        while index < text.count {
            guard text[index] == "<" else {
                result.append(text[index])
                index += 1
                continue
            }
            if text[index...].starts(with: "<!--".unicodeScalars) {
                index = end(of: "-->", in: text, from: index + 4)
                continue
            }
            // Anything else in angle brackets is the uploader's own text, such as an email address
            guard let (name, isClosing) = tagName(in: text, at: index) else {
                result.append("<")
                index += 1
                continue
            }
            index = endOfTag(in: text, from: index + 1)
            switch name {
            case "script", "style":
                if !isClosing { index = end(of: "</\(name)>", in: text, from: index) }
            case "li": result += isClosing ? ["\n"] : ["\n", "•", " "]
            case "td", "th": result.append(" ")
            case _ where breakingTags.contains(name): result.append("\n")
            default: break
            }
        }
        return result
    }

    /// The name of the HTML tag that starts here, or nil when this is not one.
    private static func tagName(in text: [Unicode.Scalar], at start: Int) -> (name: String, isClosing: Bool)? {
        var index = start + 1
        let isClosing = index < text.count && text[index] == "/"
        if isClosing { index += 1 }
        var name = ""
        while index < text.count, name.count < 11 {
            let scalar = text[index]
            guard scalar.isASCII, scalar.properties.isAlphabetic || scalar == ":" || ("0"..."9").contains(scalar) else { break }
            name.unicodeScalars.append(scalar)
            index += 1
        }
        guard index == text.count || text[index] == ">" || text[index] == "/" || text[index].properties.isWhitespace else { return nil }
        name = name.lowercased()
        let isKnown = breakingTags.contains(name) || otherTags.contains(name) || ["script", "style", "li", "td", "th"].contains(name)
        return isKnown ? (name, isClosing) : nil
    }

    /// The place after the closing bracket. One inside a quoted attribute does not count, unless a quote is missing.
    private static func endOfTag(in text: [Unicode.Scalar], from start: Int) -> Int {
        var quote: Unicode.Scalar?
        var first: Int?
        for index in start..<text.count {
            let scalar = text[index]
            if scalar == ">" {
                if quote == nil { return index + 1 }
                first = first ?? index + 1
            } else if scalar == quote {
                quote = nil
            } else if quote == nil, scalar == "\"" || scalar == "'" {
                quote = scalar
            }
        }
        // Without any bracket the text was cut off in the middle of a tag
        return first ?? text.count
    }

    private static func end(of marker: String, in text: [Unicode.Scalar], from start: Int) -> Int {
        let marker = Array(marker.unicodeScalars)
        var index = min(start, text.count)
        while index + marker.count <= text.count {
            if zip(text[index...], marker).allSatisfy({ $0.properties.lowercaseMapping == $1.properties.lowercaseMapping }) {
                return index + marker.count
            }
            index += 1
        }
        return text.count
    }

    // MARK: - Entities

    private static func decodingEntities(_ text: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(text.count)
        var index = 0
        while index < text.count {
            if text[index] == "&", let end = text[index...].prefix(12).firstIndex(of: ";"),
               let scalar = entity(String(String.UnicodeScalarView(text[(index + 1)..<end]))) {
                result.append(scalar)
                index = end + 1
            } else {
                result.append(text[index])
                index += 1
            }
        }
        return result
    }

    private static func entity(_ name: String) -> Unicode.Scalar? {
        guard name.hasPrefix("#") else { return entities[name] ?? entities[name.lowercased()] }
        let digits = name.dropFirst()
        let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap { $0 == 0 ? nil : Unicode.Scalar($0) }
    }

    // MARK: - White space

    private static func normalizingSpace(_ text: [Unicode.Scalar]) -> String {
        var result = String.UnicodeScalarView()
        var needsSpace = false, needsBreak = false
        for scalar in text {
            switch scalar {
            case "\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}": needsBreak = true
            // Invisible: zero width space, byte order mark, soft hyphen, word joiner
            case "\u{200B}", "\u{FEFF}", "\u{AD}", "\u{2060}": continue
            case _ where scalar.properties.isWhitespace: needsSpace = true
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: continue
            default:
                if !result.isEmpty {
                    if needsBreak { result.append("\n") } else if needsSpace { result.append(" ") }
                }
                needsSpace = false
                needsBreak = false
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// The names of HTML 4, with their code points.
    private static let entities: [String: Unicode.Scalar] = {
        let words = """
        quot 34 amp 38 lt 60 gt 62 nbsp 160 iexcl 161 cent 162 pound 163 curren 164 yen 165 brvbar 166 sect 167 \
        uml 168 copy 169 ordf 170 laquo 171 not 172 shy 173 reg 174 macr 175 deg 176 plusmn 177 sup2 178 sup3 179 \
        acute 180 micro 181 para 182 middot 183 cedil 184 sup1 185 ordm 186 raquo 187 frac14 188 frac12 189 \
        frac34 190 iquest 191 Agrave 192 Aacute 193 Acirc 194 Atilde 195 Auml 196 Aring 197 AElig 198 Ccedil 199 \
        Egrave 200 Eacute 201 Ecirc 202 Euml 203 Igrave 204 Iacute 205 Icirc 206 Iuml 207 ETH 208 Ntilde 209 \
        Ograve 210 Oacute 211 Ocirc 212 Otilde 213 Ouml 214 times 215 Oslash 216 Ugrave 217 Uacute 218 Ucirc 219 \
        Uuml 220 Yacute 221 THORN 222 szlig 223 agrave 224 aacute 225 acirc 226 atilde 227 auml 228 aring 229 \
        aelig 230 ccedil 231 egrave 232 eacute 233 ecirc 234 euml 235 igrave 236 iacute 237 icirc 238 iuml 239 \
        eth 240 ntilde 241 ograve 242 oacute 243 ocirc 244 otilde 245 ouml 246 divide 247 oslash 248 ugrave 249 \
        uacute 250 ucirc 251 uuml 252 yacute 253 thorn 254 yuml 255 OElig 338 oelig 339 Scaron 352 scaron 353 \
        Yuml 376 fnof 402 circ 710 tilde 732 Alpha 913 Beta 914 Gamma 915 Delta 916 Epsilon 917 Zeta 918 Eta 919 \
        Theta 920 Iota 921 Kappa 922 Lambda 923 Mu 924 Nu 925 Xi 926 Omicron 927 Pi 928 Rho 929 Sigma 931 Tau 932 \
        Upsilon 933 Phi 934 Chi 935 Psi 936 Omega 937 alpha 945 beta 946 gamma 947 delta 948 epsilon 949 zeta 950 \
        eta 951 theta 952 iota 953 kappa 954 lambda 955 mu 956 nu 957 xi 958 omicron 959 pi 960 rho 961 sigmaf 962 \
        sigma 963 tau 964 upsilon 965 phi 966 chi 967 psi 968 omega 969 thetasym 977 upsih 978 piv 982 ensp 8194 \
        emsp 8195 thinsp 8201 zwnj 8204 zwj 8205 lrm 8206 rlm 8207 ndash 8211 mdash 8212 lsquo 8216 rsquo 8217 \
        sbquo 8218 ldquo 8220 rdquo 8221 bdquo 8222 dagger 8224 Dagger 8225 bull 8226 hellip 8230 permil 8240 \
        prime 8242 Prime 8243 lsaquo 8249 rsaquo 8250 oline 8254 frasl 8260 euro 8364 image 8465 weierp 8472 \
        real 8476 trade 8482 alefsym 8501 larr 8592 uarr 8593 rarr 8594 darr 8595 harr 8596 crarr 8629 lArr 8656 \
        uArr 8657 rArr 8658 dArr 8659 hArr 8660 forall 8704 part 8706 exist 8707 empty 8709 nabla 8711 isin 8712 \
        notin 8713 ni 8715 prod 8719 sum 8721 minus 8722 lowast 8727 radic 8730 prop 8733 infin 8734 ang 8736 \
        and 8743 or 8744 cap 8745 cup 8746 int 8747 there4 8756 sim 8764 cong 8773 asymp 8776 ne 8800 equiv 8801 \
        le 8804 ge 8805 sub 8834 sup 8835 nsub 8836 sube 8838 supe 8839 oplus 8853 otimes 8855 perp 8869 sdot 8901 \
        lceil 8968 rceil 8969 lfloor 8970 rfloor 8971 lang 9001 rang 9002 loz 9674 spades 9824 clubs 9827 hearts 9829 \
        diams 9830 apos 39
        """.split(whereSeparator: \.isWhitespace)
        var table: [String: Unicode.Scalar] = [:]
        for index in stride(from: 0, to: words.count - 1, by: 2) {
            table[String(words[index])] = UInt32(words[index + 1]).flatMap(Unicode.Scalar.init)
        }
        return table
    }()
}
