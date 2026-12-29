//
//  PictureBars.swift
//  LostArchiveTV
//

import CoreGraphics
import Foundation
import ImageIO

/// Where the picture is in a file whose bars are black. Fractions of the file's width and height, the same on both opposite
/// sides. Never lines: the pictures that are measured have other sizes than the film.
struct PictureCrop: Equatable, Sendable {
    /// Width by height of the file as it is shown. Its pixels need not be square.
    var aspect: Double
    /// Black at the left and at the right, each.
    var x: Double
    /// Black at the top and at the bottom, each.
    var y: Double

    /// Cuts off no more than either of the two.
    func limited(to other: PictureCrop?) -> PictureCrop? {
        guard let other else { return nil }
        let least = PictureCrop(aspect: other.aspect, x: min(x, other.x), y: min(y, other.y))
        return least.x > 0 || least.y > 0 ? least : nil
    }

    /// Whether a picture with these bars would lose something. Less than half a line is the rounding between pictures of different
    /// sizes: the one that is kept of a film 854 wide has 853 columns.
    func cuts(_ bars: PictureBars) -> Bool {
        func isLess(_ edge: PictureBars.Edge, than cut: Double) -> Bool { bars[edge] < cut - bars.grain(edge) / 2 }
        return isLess(.left, than: x) || isLess(.right, than: x) || isLess(.top, than: y) || isLess(.bottom, than: y)
    }
}

/// The black bars of one picture, see docs/black_bars.md.
struct PictureBars: Equatable, Sendable {
    enum Edge: Int, CaseIterable, Sendable { case left, top, right, bottom }

    /// The bar at each edge, as a fraction of the width or the height. By `Edge`.
    private(set) var bars: [Double]
    /// How far each edge has nothing that counts as picture. More than the bar in a small picture whose bright edge throws a shadow.
    private(set) var empty: [Double]
    /// Whether the picture is lit along its edge, so that it does end there. A title on black or a dark scene says nothing
    /// about where the picture ends.
    private(set) var witnesses: [Bool]
    /// How many lines were measured.
    let columns: Int, rows: Int

    subscript(edge: Edge) -> Double { bars[edge.rawValue] }
    func isWitness(_ edge: Edge) -> Bool { witnesses[edge.rawValue] }
    /// The finest difference that this picture can show at an edge.
    func grain(_ edge: Edge) -> Double { 1 / Double(edge == .left || edge == .right ? columns : rows) }

    /// Brighter than this is no black. The bars of old tapes are up to 6.
    static let black: UInt8 = 9
    /// Beside a bright edge a JPEG can leave a shadow of it in the bar, up to so bright and, in its blocks of 8, so many lines wide.
    private static let ringing: (brightest: UInt8, lines: Int) = (24, 9)
    /// So much of a line may be brighter, for the noise in a bar.
    private static let noise = 0.005
    /// So much of the first line of a picture has to be.
    private static let lit = 0.4

    /// - Returns: nil for a picture that is all black.
    init?(_ picture: PixelBlock, over black: UInt8 = PictureBars.black) {
        let width = picture.width, height = picture.height
        guard width > 0, height > 0 else { return nil }
        let bright = picture.brightPixels(over: black)
        let isLitRow = bright.rows.map { Double($0) > Self.noise * Double(width) }
        let isLitColumn = bright.columns.map { Double($0) > Self.noise * Double(height) }
        guard let top = isLitRow.firstIndex(of: true), let last = isLitRow.lastIndex(of: true),
              let left = isLitColumn.firstIndex(of: true), let end = isLitColumn.lastIndex(of: true) else { return nil }
        columns = width
        rows = height
        bars = [Double(left) / Double(width), Double(top) / Double(height),
                Double(width - 1 - end) / Double(width), Double(height - 1 - last) / Double(height)]
        empty = bars

        // Not the very first line, which is often half black
        let inside = max(1, Int((Double(min(width, height)) * 0.008).rounded()))
        guard min(end - left, last - top) + 1 >= 4 * inside else {
            witnesses = [false, false, false, false]
            return
        }
        let across = left...end, down = top...last
        witnesses = [picture.share(over: black, columns: (left + inside)...(left + inside), rows: down),
                     picture.share(over: black, columns: across, rows: (top + inside)...(top + inside)),
                     picture.share(over: black, columns: (end - inside)...(end - inside), rows: down),
                     picture.share(over: black, columns: across, rows: (last - inside)...(last - inside))].map { $0 >= Self.lit }
    }

    /// Only where real black lies outside the shadow: whatever reaches the edge of the file is picture.
    private mutating func leaveOutShadows(_ picture: PixelBlock) {
        guard bars.contains(where: { $0 > 0 }), let bright = PictureBars(picture, over: Self.ringing.brightest) else { return }
        for edge in Edge.allCases where self[edge] > 0 {
            let shadow = Int(((bright[edge] - self[edge]) / grain(edge)).rounded())
            if shadow <= Self.ringing.lines { empty[edge.rawValue] = bright[edge] }
        }
    }

    /// Of a picture that a film was decoded to. It has the shape of the film.
    static func decoded(_ data: Data) -> (bars: PictureBars?, aspect: Double)? {
        guard let picture = PixelBlock(data) else { return nil }
        return (PictureBars(picture), Double(picture.width) / Double(picture.height))
    }

    /// Of one of the Archive's small pictures.
    static func small(_ data: Data, ofShape aspect: Double) -> PictureBars? {
        guard let film = PixelBlock(data)?.withoutPadding(for: aspect) else { return nil }
        var bars = PictureBars(film)
        bars?.leaveOutShadows(film)
        return bars
    }
}

/// How bright the pixels of a picture are, from 0 to 255.
struct PixelBlock {
    let width: Int, height: Int
    private let pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image)
    }

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        // In the colours of the picture itself: converting them makes the darkest ones brighter. Not every kind can be drawn in.
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput && !CGColorSpaceUsesExtendedRange($0) ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        var colours = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = colours.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: own, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        self.init(width: width, height: height, pixels: colours.withUnsafeBufferPointer { colour in
            [UInt8](unsafeUninitializedCapacity: width * height) { grey, count in
                for index in 0..<width * height {
                    let at = index * 4
                    grey[index] = UInt8((299 * Int(colour[at]) + 587 * Int(colour[at + 1]) + 114 * Int(colour[at + 2]) + 500) / 1000)
                }
                count = width * height
            }
        })
    }

    /// How many pixels of each line are brighter.
    func brightPixels(over limit: UInt8) -> (rows: [Int], columns: [Int]) {
        var rows = [Int](repeating: 0, count: height), columns = [Int](repeating: 0, count: width)
        pixels.withUnsafeBufferPointer { pixels in
            columns.withUnsafeMutableBufferPointer { columns in
                for row in 0..<height {
                    var count = 0
                    for column in 0..<width where pixels[row * width + column] > limit {
                        count += 1
                        columns[column] += 1
                    }
                    rows[row] = count
                }
            }
        }
        return (rows, columns)
    }

    func share(over limit: UInt8, columns: ClosedRange<Int>, rows: ClosedRange<Int>) -> Double {
        let bright = rows.reduce(0) { sum, row in sum + columns.count { pixels[row * width + $0] > limit } }
        return Double(bright) / Double(columns.count * rows.count)
    }

    /// The Archive makes many of its small pictures 160 by 110, whatever the shape of the film. Most are the film squeezed into
    /// that shape, where every fraction stays the same. In some the film keeps its shape, with dark grey around it. That grey is
    /// no bar of the film.
    func withoutPadding(for aspect: Double) -> PixelBlock {
        guard let film = padded(for: aspect) else { return self }
        let inner = film.rows.flatMap { row in film.columns.map { pixels[row * width + $0] } }
        return PixelBlock(width: film.columns.count, height: film.rows.count, pixels: inner)
    }

    /// - Returns: where the film is in the grey, or nil when there is none.
    func padded(for aspect: Double) -> (columns: Range<Int>, rows: Range<Int>)? {
        let shape = Double(width) / Double(height)
        guard aspect > 0, abs(shape / aspect - 1) > 0.03 else { return nil }
        let isTall = shape < aspect
        let edge = Int((isTall ? (Double(height) - Double(width) / aspect) / 2 : (Double(width) - Double(height) * aspect) / 2).rounded())
        guard edge >= 2 else { return nil }
        // The Archive makes the film a line or two larger than that, because its size has to be even
        for edge in stride(from: edge, through: max(1, edge - 2), by: -1) {
            let columns = isTall ? 0..<width : edge..<width - edge, rows = isTall ? edge..<height - edge : 0..<height
            if isGrey(outside: columns, rows) { return (columns, rows) }
        }
        return nil
    }

    private func isGrey(outside columns: Range<Int>, _ rows: Range<Int>) -> Bool {
        var outer: [Double] = []
        for row in 0..<height {
            for column in 0..<width where !(rows.contains(row) && columns.contains(column)) { outer.append(Double(pixels[row * width + column])) }
        }
        let mean = outer.reduce(0, +) / Double(outer.count)
        let spread = (outer.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(outer.count)).squareRoot()
        return mean > Double(Self.darkest) && spread < 2
    }

    private static let darkest = PictureBars.black
}
