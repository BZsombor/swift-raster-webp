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

        /// The most chain links followed while the chains rarely give the copy that is taken,
        /// as in photos, where most links are hash collisions that only cost memory accesses.
        let shallowChainDepth: Int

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

        // Unchecked access (docs/unsafe-audit.md). Every index is in range by construction:
        // a position and the pixel after it are below `pixelCount`; a hash is below the number
        // of heads, because it keeps the top `hashBits` bits; a ring index is a position below
        // `pixelCount` masked to the ring, so it is below `links.count`; chain positions are
        // earlier than the position being searched, and copies end within the image.
        precondition(heads.count == 1 &<< hashBits && links.count == min(pixelCount, ringMask &+ 1))
        heads.withMutableElementSpan { heads in
            links.withMutableElementSpan { links in
                unsafe heads.withUnchecked { heads in
                    unsafe links.withUnchecked { links in
                        unsafe pixels.withUnchecked { pixels in
                            unsafe search(
                                pixels,
                                width: width,
                                heads: heads,
                                links: links,
                                ringMask: ringMask,
                                hashShift: hashShift,
                                settings: settings,
                                into: &parse
                            )
                        }
                    }
                }
            }
        }
        return parse
    }

    /// Finds the copies of the parse with the chains in `heads` and `links`, which hold -1.
    @unsafe @inline(always)
    private static func search(
        _ pixels: UnsafeBufferPointer<UInt32>,
        width: Int,
        heads: UnsafeMutableBufferPointer<Int32>,
        links: UnsafeMutableBufferPointer<Int32>,
        ringMask: Int,
        hashShift: UInt64,
        settings: Settings,
        into parse: inout Parse
    ) {
        let pixelCount = pixels.count

        /// Links `position` into its chain and returns the previous position with the same
        /// hash, the start of the chain before it, or -1.
        @inline(always) func link(_ position: Int) -> Int {
            let hash = Self.hash(unsafe pixels[position], unsafe pixels[position &+ 1], hashShift)
            let previous = unsafe heads[hash]
            unsafe links[position & ringMask] = previous
            unsafe heads[hash] = Int32(truncatingIfNeeded: position)
            return Int(previous)
        }

        // How often a chain gives the copy that is taken, as a moving average over the last
        // few hundred searches in units of 2^-20. Below one search in 16, the chains are
        // followed only `shallowChainDepth` links.
        var chainRate: UInt32 = 1 &<< 20
        let rateThreshold: UInt32 = 1 &<< 16

        /// Links `position` and returns the longest copy of the pixels there.
        @inline(always) func find(_ position: Int) -> (length: Int, distance: Int) {
            let chain = position &+ 1 < pixelCount ? link(position) : -1
            let depth = chainRate >= rateThreshold ? settings.chainDepth : settings.shallowChainDepth
            let match = unsafe longestMatch(
                pixels,
                at: position,
                width: width,
                chain: chain,
                links: UnsafeBufferPointer(links),
                ringMask: ringMask,
                chainDepth: depth
            )
            let wins = match.fromChain && match.length >= settings.minimumLength
            chainRate = chainRate &- chainRate &>> 8 &+ (wins ? 4096 : 0)
            return (match.length, match.distance)
        }

        var position = 0
        while position < pixelCount {
            var match = find(position)
            if match.length < settings.minimumLength {
                position &+= 1
                continue
            }
            // The positions up to `linked` are in their chains.
            var linked = position
            if settings.lazy, position &+ 1 < pixelCount {
                let next = find(position &+ 1)
                linked = position &+ 1
                if next.length > match.length {
                    position &+= 1
                    match = next
                }
            }
            parse.addCopy(at: position, length: match.length, distance: match.distance)
            // The other positions of the copy are linked for later searches; the last pixel of
            // the image starts no pair.
            let end = min(position &+ match.length, pixelCount &- 1)
            var inside = linked &+ 1
            while inside < end {
                _ = link(inside)
                inside &+= 1
            }
            position &+= match.length
        }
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
    /// sources and have the shortest distance codes. Then the chain is followed from `chain`,
    /// the nearest earlier position with the same hash; a farther match replaces a nearer one
    /// only when it is longer.
    @unsafe @inline(always)
    private static func longestMatch(
        _ pixels: UnsafeBufferPointer<UInt32>,
        at position: Int,
        width: Int,
        chain: Int,
        links: UnsafeBufferPointer<Int32>,
        ringMask: Int,
        chainDepth: Int
    ) -> (length: Int, distance: Int, fromChain: Bool) {
        let maximumLength = min(Parse.maximumLength, pixels.count &- position)
        var bestLength = 0
        var bestDistance = 0
        if position >= 1 {
            bestLength = unsafe matchLength(pixels, position, position &- 1, maximumLength)
            bestDistance = 1
        }
        if position >= width, width > 1, bestLength < maximumLength {
            let length = unsafe matchLength(pixels, position, position &- width, maximumLength)
            if length > bestLength {
                bestLength = length
                bestDistance = width
            }
        }
        guard maximumLength >= 2, bestLength < maximumLength else {
            return (bestLength, bestDistance, false)
        }

        var candidate = chain
        var fromChain = false
        var depth = 0
        while candidate >= 0, depth < chainDepth {
            let distance = position &- candidate
            if distance > Parse.maximumDistance {
                break
            }
            // A longer match must also differ nowhere up to the current best length.
            if unsafe pixels[candidate &+ bestLength] == pixels[position &+ bestLength] {
                let length = unsafe matchLength(pixels, position, candidate, maximumLength)
                if length > bestLength {
                    bestLength = length
                    bestDistance = distance
                    fromChain = true
                    if length == maximumLength {
                        break
                    }
                }
            }
            let next = Int(unsafe links[candidate & ringMask])
            // An older link in the ring has been replaced by a newer position.
            if next >= candidate {
                break
            }
            candidate = next
            depth &+= 1
        }
        return (bestLength, bestDistance, fromChain)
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

    /// The number of equal pixels from `position` and from the earlier `source`, up to
    /// `maximum`, which ends within the image.
    @unsafe @inline(always)
    private static func matchLength(
        _ pixels: UnsafeBufferPointer<UInt32>,
        _ position: Int,
        _ source: Int,
        _ maximum: Int
    ) -> Int {
        var length = 0
        while length < maximum, unsafe pixels[position &+ length] == pixels[source &+ length] {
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
        var codes = [UInt8](repeating: 0, count: 7 &* width &+ 9)
        for code in stride(from: 120, through: 1, by: -1) {
            codes[distance(shortCode: code, width: width)] = UInt8(truncatingIfNeeded: code)
        }
        return codes
    }

    /// The distance in scan-line order that a short code from 1 to 120 stands for.
    static func distance(shortCode: Int, width: Int) -> Int {
        let offsets = LosslessTables.distanceOffsets
        let x = Int(offsets[(shortCode &- 1) &* 2])
        let y = Int(offsets[(shortCode &- 1) &* 2 &+ 1])
        return max(x &+ y &* width, 1)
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
