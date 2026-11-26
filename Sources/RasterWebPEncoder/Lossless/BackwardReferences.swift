internal import RasterWebPCore

/// The LZ77 parse of an image: which pixels are copied from earlier ones (RFC 9649, section 3.6.2).
///
/// The pixels that are not copied stay in the image itself, so the parse keeps only the copies:
/// one bit per pixel that marks where a copy starts, and four bytes per copy.
struct Parse {
    /// The longest copy that VP8L can describe.
    static var maximumLength: Int { 4096 }

    /// The longest distance in scan-line order that VP8L can describe: distance codes reach
    /// 2^20, and the first 120 codes stand for nearby pixels.
    static var maximumDistance: Int { (1 << 20) - 120 }

    /// Each copy's length minus one in the low 12 bits, and its distance above them.
    private(set) var copies: [UInt32] = []

    /// One bit for each pixel, set where a copy starts.
    private(set) var starts: [UInt64]

    init(pixelCount: Int) {
        starts = [UInt64](repeating: 0, count: (pixelCount &+ 63) &>> 6)
    }

    mutating func addCopy(at position: Int, length: Int, distance: Int) {
        starts[position &>> 6] |= 1 &<< UInt64(truncatingIfNeeded: position & 63)
        copies.append(UInt32(truncatingIfNeeded: distance) &<< 12 | UInt32(truncatingIfNeeded: length &- 1))
    }

    /// Calls `literal` for every pixel that is not copied and `copy` for every copy, in order.
    @inline(always)
    func forEach(
        pixelCount: Int,
        literal: (_ position: Int) -> Void,
        copy: (_ position: Int, _ length: Int, _ distance: Int) -> Void
    ) {
        starts.withElementSpan { starts in
            copies.withElementSpan { copies in
                var position = 0
                var next = 0
                while position < pixelCount {
                    if starts[position &>> 6] &>> UInt64(truncatingIfNeeded: position & 63) & 1 != 0 {
                        let entry = copies[next]
                        next &+= 1
                        let length = Int(truncatingIfNeeded: entry & 0xFFF) &+ 1
                        copy(position, length, Int(truncatingIfNeeded: entry &>> 12))
                        position &+= length
                    } else {
                        literal(position)
                        position &+= 1
                    }
                }
            }
        }
    }
}

/// Finds copies with hash chains over pairs of pixels.
///
/// Every position is linked to the previous position whose pair of pixels has the same hash. The
/// links live in a ring of 2^20 entries, the reach of a distance, so the chains take at most
/// 4 MB however large the image is. The number of links followed per position is fixed by the
/// effort level, so the time grows linearly with the pixel count whatever the pixels are.
enum MatchFinder {
    /// How hard the search works.
    struct Settings {
        /// The most chain links followed at a position.
        let chainDepth: Int

        /// Whether a copy waits a pixel when the next position starts a longer one.
        let lazy: Bool

        /// The shortest copy worth taking.
        let minimumLength: Int
    }

    static var ringBits: Int { 20 }

    /// The hash bits for an image of `pixelCount` pixels, from 8 to 18: about one head for
    /// every two pixels, which costs no measurable compression.
    static func hashBits(pixelCount: Int) -> Int {
        var hashBits = 8
        while hashBits < 18, 1 &<< hashBits < pixelCount &>> 1 {
            hashBits &+= 1
        }
        return hashBits
    }

    static func parse(_ pixels: Span<UInt32>, width: Int, settings: Settings) -> Parse {
        let pixelCount = pixels.count
        var parse = Parse(pixelCount: pixelCount)
        guard pixelCount > 1 else { return parse }

        let hashBits = Self.hashBits(pixelCount: pixelCount)
        var heads = [Int32](repeating: -1, count: 1 &<< hashBits)
        var links = [Int32](repeating: -1, count: min(pixelCount, 1 &<< ringBits))
        let ringMask = (1 &<< ringBits) &- 1
        let hashShift = UInt64(truncatingIfNeeded: 64 &- hashBits)

        heads.withMutableElementSpan { heads in
            links.withMutableElementSpan { links in
                var inserted = 0
                /// Links every position before `end` into its chain.
                func insert(upTo end: Int) {
                    let last = min(end, pixelCount &- 1)
                    while inserted < last {
                        let hash = Self.hash(pixels[inserted], pixels[inserted &+ 1], hashShift)
                        links[inserted & ringMask] = heads[hash]
                        heads[hash] = Int32(truncatingIfNeeded: inserted)
                        inserted &+= 1
                    }
                }
                func find(_ position: Int) -> (length: Int, distance: Int) {
                    insert(upTo: position)
                    return Self.longestMatch(
                        pixels,
                        at: position,
                        width: width,
                        heads: heads.span,
                        links: links.span,
                        ringMask: ringMask,
                        hashShift: hashShift,
                        chainDepth: settings.chainDepth
                    )
                }

                var position = 0
                while position < pixelCount {
                    var match = find(position)
                    if match.length < settings.minimumLength {
                        position &+= 1
                        continue
                    }
                    if settings.lazy, position &+ 1 < pixelCount {
                        let next = find(position &+ 1)
                        if next.length > match.length {
                            position &+= 1
                            match = next
                        }
                    }
                    parse.addCopy(at: position, length: match.length, distance: match.distance)
                    position &+= match.length
                }
            }
        }
        return parse
    }

    /// The hash of a pair of pixels, `64 - hashShift` bits wide.
    @inline(always)
    static func hash(_ first: UInt32, _ second: UInt32, _ hashShift: UInt64) -> Int {
        let pair = UInt64(first) | UInt64(second) &<< 32
        return Int(truncatingIfNeeded: (pair &* 0x9E37_79B9_7F4A_7C15) &>> hashShift)
    }

    /// Returns the longest earlier copy of the pixels at `position`, or a length below 2.
    ///
    /// The pixel to the left and the one above are tried first: they are the most common
    /// sources and have the shortest distance codes. Then the chain is followed from the
    /// nearest position; a farther match replaces a nearer one only when it is longer.
    @inline(always)
    private static func longestMatch(
        _ pixels: Span<UInt32>,
        at position: Int,
        width: Int,
        heads: Span<Int32>,
        links: Span<Int32>,
        ringMask: Int,
        hashShift: UInt64,
        chainDepth: Int
    ) -> (length: Int, distance: Int) {
        let maximumLength = min(Parse.maximumLength, pixels.count &- position)
        var bestLength = 0
        var bestDistance = 0
        if position >= 1 {
            bestLength = matchLength(pixels, position, position &- 1, maximumLength)
            bestDistance = 1
        }
        if position >= width, width > 1, bestLength < maximumLength {
            let length = matchLength(pixels, position, position &- width, maximumLength)
            if length > bestLength {
                bestLength = length
                bestDistance = width
            }
        }
        guard maximumLength >= 2, bestLength < maximumLength else {
            return (bestLength, bestDistance)
        }

        var candidate = Int(heads[hash(pixels[position], pixels[position &+ 1], hashShift)])
        var depth = 0
        while candidate >= 0, depth < chainDepth {
            let distance = position &- candidate
            if distance > Parse.maximumDistance {
                break
            }
            // A longer match must also differ nowhere up to the current best length.
            if pixels[candidate &+ bestLength] == pixels[position &+ bestLength] {
                let length = matchLength(pixels, position, candidate, maximumLength)
                if length > bestLength {
                    bestLength = length
                    bestDistance = distance
                    if length == maximumLength {
                        break
                    }
                }
            }
            let next = Int(links[candidate & ringMask])
            // An older link in the ring has been replaced by a newer position.
            if next >= candidate {
                break
            }
            candidate = next
            depth &+= 1
        }
        return (bestLength, bestDistance)
    }

    /// The number of equal pixels from `position` and from the earlier `source`.
    @inline(always)
    static func matchLength(_ pixels: Span<UInt32>, _ position: Int, _ source: Int, _ maximum: Int) -> Int {
        var length = 0
        while length < maximum, pixels[position &+ length] == pixels[source &+ length] {
            length &+= 1
        }
        return length
    }
}

/// The codes of copy lengths and distances (RFC 9649, section 3.6.2).
enum CopyCodes {
    /// Splits a length or distance code of 1 or more into a prefix symbol and extra bits.
    @inline(always)
    static func prefix(_ value: Int) -> (symbol: Int, extraBitCount: Int, extraBits: UInt32) {
        let offset = value &- 1
        guard offset >= 4 else {
            return (offset, 0, 0)
        }
        let highestBit = Int.bitWidth &- 1 &- offset.leadingZeroBitCount
        let second = (offset &>> (highestBit &- 1)) & 1
        let extraBitCount = highestBit &- 1
        return (
            2 &* highestBit &+ second, extraBitCount, UInt32(truncatingIfNeeded: offset & ((1 &<< extraBitCount) &- 1))
        )
    }

    /// For each distance in scan-line order up to the largest one that a short code reaches,
    /// the smallest short code for it, or 0.
    ///
    /// The 120 short codes stand for nearby pixels in two dimensions (RFC 9649, section
    /// 3.6.2.2.1); with a narrow image several of them can mean the same distance.
    static func shortDistanceCodes(width: Int) -> [UInt8] {
        let offsets = LosslessTables.distanceOffsets
        var codes = [UInt8](repeating: 0, count: 7 &* width &+ 9)
        for code in stride(from: 120, through: 1, by: -1) {
            let x = Int(offsets[(code &- 1) &* 2])
            let y = Int(offsets[(code &- 1) &* 2 &+ 1])
            codes[max(x &+ y &* width, 1)] = UInt8(truncatingIfNeeded: code)
        }
        return codes
    }

    /// The distance code of a distance: its short code, or the distance plus 120.
    @inline(always)
    static func distanceCode(_ distance: Int, shortCodes: Span<UInt8>) -> Int {
        if distance < shortCodes.count {
            let code = Int(shortCodes[distance])
            if code != 0 {
                return code
            }
        }
        return distance &+ 120
    }
}
