/// Writes an entropy-coded image: its LZ77 parse, its color cache and its prefix code groups
/// (RFC 9649, section 3.7).
enum EntropyCoder {
    static var literalCount: Int { 256 }
    static var lengthPrefixCount: Int { 24 }
    static var cacheHashMultiplier: UInt32 { 0x1E35_A7BD }

    /// What the entropy coder does at an effort level.
    struct Settings {
        let matches: MatchFinder.Settings

        /// The largest color cache that is considered, as a number of index bits from 0 to 10.
        let maximumCacheBits: Int

        /// How the main image is divided into prefix code groups, or `nil` for one group.
        let groups: Grouping.Settings?

        /// How the main image is parsed again at the smallest estimated cost, or `nil` to keep
        /// the parse of `matches`.
        let optimalParse: MatchFinder.OptimalSettings?
    }

    /// The counts of the five alphabets of one prefix code group.
    struct Histograms {
        var green: [UInt32]
        var red = [UInt32](repeating: 0, count: 256)
        var blue = [UInt32](repeating: 0, count: 256)
        var alpha = [UInt32](repeating: 0, count: 256)
        var distance = [UInt32](repeating: 0, count: 40)

        init(cacheBits: Int) {
            green = [UInt32](repeating: 0, count: 256 + 24 + (cacheBits > 0 ? 1 << cacheBits : 0))
        }

        /// Counts a symbol.
        @inline(always)
        mutating func add(_ symbol: Symbol) {
            switch symbol {
            case .literal(let pixel):
                green[Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)] &+= 1
                red[Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)] &+= 1
                blue[Int(truncatingIfNeeded: pixel & 0xFF)] &+= 1
                alpha[Int(truncatingIfNeeded: pixel &>> 24)] &+= 1
            case .cacheIndex(let index):
                green[literalCount &+ lengthPrefixCount &+ index] &+= 1
            case .copy(let length, let distanceCode):
                green[literalCount &+ CopyCodes.prefix(length).symbol] &+= 1
                distance[CopyCodes.prefix(distanceCode).symbol] &+= 1
            }
        }

        /// Adds the counts of other histograms with the same cache size.
        mutating func add(_ other: Histograms) {
            for index in green.indices { green[index] &+= other.green[index] }
            for index in 0..<256 {
                red[index] &+= other.red[index]
                blue[index] &+= other.blue[index]
                alpha[index] &+= other.alpha[index]
            }
            for index in 0..<40 { distance[index] &+= other.distance[index] }
        }

        /// The estimated size of the symbols and of the five codes' descriptions, in bits with
        /// 16 fraction bits.
        func estimatedCost(table: Span<UInt32>) -> UInt64 {
            var total: UInt64 = 0
            for counts in [green, red, blue, alpha, distance] {
                counts.withElementSpan { counts in
                    total &+= CostModel.estimatedBits(counts, table: table)
                    total &+= CostModel.estimatedDescriptionBits(counts)
                }
            }
            return total
        }
    }

    /// Writes an image of `width`-pixel rows.
    ///
    /// The main image may divide its pixels into blocks that each use one of several prefix code
    /// groups. The images that hold the data of transforms have one group by definition.
    static func write(
        _ pixels: Span<UInt32>,
        width: Int,
        isMain: Bool,
        settings: Settings,
        to writer: inout BitWriter
    ) {
        var parse = MatchFinder.parse(pixels, width: width, settings: settings.matches)
        let shortCodes = CopyCodes.shortDistanceCodes(width: width)
        shortCodes.withElementSpan { shortCodes in
            var (cacheBits, histograms) = chooseCache(
                pixels,
                parse,
                shortCodes: shortCodes,
                maximumBits: settings.maximumCacheBits
            )
            if isMain, let optimal = settings.optimalParse {
                for _ in 0..<optimal.iterations {
                    let costs = CostModel.log2Table.withElementSpan { CostTables([histograms], table: $0) }
                    parse = MatchFinder.optimalParse(
                        pixels,
                        width: width,
                        cacheBits: cacheBits,
                        costs: costs,
                        shortCodes: shortCodes,
                        settings: optimal
                    )
                    (cacheBits, histograms) = chooseCache(
                        pixels,
                        parse,
                        shortCodes: shortCodes,
                        maximumBits: settings.maximumCacheBits
                    )
                }
            }
            let image = Image(width: width, pixelCount: pixels.count, parse: parse, cacheBits: cacheBits)

            var grouping: Grouping?
            if isMain, let groupSettings = settings.groups {
                grouping = Grouping(image, pixels, shortCodes, single: histograms, settings: groupSettings)
            }

            if cacheBits > 0 {
                writer.write(1, count: 1)
                writer.write(UInt32(cacheBits), count: 4)
            } else {
                writer.write(0, count: 1)
            }
            if isMain {
                writer.write(grouping == nil ? 0 : 1, count: 1)
            }

            let groupCodes: [CodeGroup]
            if let grouping {
                writer.write(UInt32(grouping.blockBits &- 2), count: 3)
                let entropyImage = grouping.blockGroups.map { 0xFF00_0000 | $0 &<< 8 }
                entropyImage.withElementSpan {
                    write($0, width: grouping.blockColumns, isMain: false, settings: settings, to: &writer)
                }
                groupCodes = grouping.histograms.map(CodeGroup.init)
            } else {
                groupCodes = [CodeGroup(histograms)]
            }
            for group in groupCodes {
                group.writeDefinitions(to: &writer)
            }

            if isMain {
                var bits = 0
                for (group, histograms) in zip(groupCodes, grouping?.histograms ?? [histograms]) {
                    bits &+= group.bitCount(histograms)
                }
                writer.reserve(bits: bits)
            }

            let blockBits = grouping?.blockBits ?? 0
            let blockColumns = grouping?.blockColumns ?? 1
            let blockGroups = grouping?.blockGroups ?? [0]
            blockGroups.withElementSpan { blockGroups in
                image.forEachSymbol(pixels, shortCodes) { position, symbol in
                    var group = 0
                    if blockBits > 0 {
                        let row = position / width
                        let column = position &- row &* width
                        group = Int(
                            truncatingIfNeeded: blockGroups[
                                (row &>> blockBits) &* blockColumns &+ (column &>> blockBits)
                            ]
                        )
                    }
                    groupCodes[group].write(symbol, to: &writer)
                }
            }
        }
    }

    /// One symbol of an entropy-coded image.
    enum Symbol {
        /// A pixel coded by its four channels.
        case literal(UInt32)
        /// A pixel found in the color cache.
        case cacheIndex(Int)
        /// A copy, with its length and its distance code.
        case copy(length: Int, distanceCode: Int)
    }

    /// The parse and the color cache of an image, which give the symbols that code its pixels.
    struct Image {
        let width: Int
        let pixelCount: Int
        let parse: Parse
        let cacheBits: Int

        /// Calls `body` with every symbol and the position of its first pixel, simulating the
        /// color cache as decoders fill it. `pixels` are the image's pixels, and `shortCodes`
        /// the short distance codes for its width.
        @inline(always)
        func forEachSymbol(
            _ pixels: Span<UInt32>,
            _ shortCodes: Span<UInt8>,
            _ body: (_ position: Int, _ symbol: Symbol) -> Void
        ) {
            var cache = [UInt32](repeating: 0, count: cacheBits > 0 ? 1 << cacheBits : 0)
            let cacheShift = UInt32(truncatingIfNeeded: 32 &- cacheBits)
            let usesCache = cacheBits > 0
            cache.withMutableElementSpan { cache in
                parse.forEach(pixelCount: pixels.count) { position in
                    let pixel = pixels[position]
                    if usesCache {
                        let slot = Int(truncatingIfNeeded: (pixel &* cacheHashMultiplier) &>> cacheShift)
                        if cache[slot] == pixel {
                            body(position, .cacheIndex(slot))
                            return
                        }
                        cache[slot] = pixel
                    }
                    body(position, .literal(pixel))
                } copy: { position, length, distance in
                    body(
                        position,
                        .copy(length: length, distanceCode: CopyCodes.distanceCode(distance, shortCodes: shortCodes))
                    )
                    if usesCache {
                        var index = position
                        while index < position &+ length {
                            let pixel = pixels[index]
                            cache[Int(truncatingIfNeeded: (pixel &* cacheHashMultiplier) &>> cacheShift)] = pixel
                            index &+= 1
                        }
                    }
                }
            }
        }
    }

    /// The five prefix codes of one group.
    struct CodeGroup {
        let green: PrefixCode
        let red: PrefixCode
        let blue: PrefixCode
        let alpha: PrefixCode
        let distance: PrefixCode

        init(_ histograms: Histograms) {
            green = PrefixCode(counts: histograms.green)
            red = PrefixCode(counts: histograms.red)
            blue = PrefixCode(counts: histograms.blue)
            alpha = PrefixCode(counts: histograms.alpha)
            distance = PrefixCode(counts: histograms.distance)
        }

        func writeDefinitions(to writer: inout BitWriter) {
            for code in [green, red, blue, alpha, distance] {
                code.writeDefinition(to: &writer)
            }
        }

        /// The number of bits that the symbols counted in `histograms` take with these codes,
        /// extra bits included: their number depends only on the prefix symbol.
        func bitCount(_ histograms: Histograms) -> Int {
            /// The bits of the symbols in `range`; with `extra`, the range holds prefix symbols.
            func bits(_ code: PrefixCode, _ counts: [UInt32], _ range: Range<Int>, extra: Bool = false) -> Int {
                var total = 0
                for symbol in range {
                    let prefix = symbol &- range.lowerBound
                    let extraBits = extra && prefix >= 4 ? (prefix &- 2) &>> 1 : 0
                    total &+= Int(counts[symbol]) &* (Int(code.lengths[symbol]) &+ extraBits)
                }
                return total
            }
            let copies = literalCount..<(literalCount &+ lengthPrefixCount)
            return bits(green, histograms.green, 0..<literalCount)
                &+ bits(green, histograms.green, copies, extra: true)
                &+ bits(green, histograms.green, copies.upperBound..<histograms.green.count)
                &+ bits(red, histograms.red, 0..<256) &+ bits(blue, histograms.blue, 0..<256)
                &+ bits(alpha, histograms.alpha, 0..<256)
                &+ bits(distance, histograms.distance, 0..<histograms.distance.count, extra: true)
        }

        @inline(always)
        func write(_ symbol: Symbol, to writer: inout BitWriter) {
            switch symbol {
            case .literal(let pixel):
                green.write(Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF), to: &writer)
                red.write(Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF), to: &writer)
                blue.write(Int(truncatingIfNeeded: pixel & 0xFF), to: &writer)
                alpha.write(Int(truncatingIfNeeded: pixel &>> 24), to: &writer)
            case .cacheIndex(let index):
                green.write(literalCount &+ lengthPrefixCount &+ index, to: &writer)
            case .copy(let length, let distanceCode):
                let lengthPrefix = CopyCodes.prefix(length)
                green.write(literalCount &+ lengthPrefix.symbol, to: &writer)
                writer.write(lengthPrefix.extraBits, count: lengthPrefix.extraBitCount)
                let distancePrefix = CopyCodes.prefix(distanceCode)
                distance.write(distancePrefix.symbol, to: &writer)
                writer.write(distancePrefix.extraBits, count: distancePrefix.extraBitCount)
            }
        }
    }

    /// Chooses the color cache size with the smallest estimated cost, and returns it with the
    /// histograms of the image coded with that cache.
    ///
    /// Every size from 1 to `maximumBits` index bits is simulated at once: the cache index of a
    /// size is the top bits of the same hash. For each size only the hits are counted; the
    /// misses are the literals minus the hits.
    private static func chooseCache(
        _ pixels: Span<UInt32>,
        _ parse: Parse,
        shortCodes: Span<UInt8>,
        maximumBits: Int
    ) -> (bits: Int, histograms: Histograms) {
        var plain = Histograms(cacheBits: 0)
        // The caches of all sizes: the cache of `bits` index bits starts at `1 << bits`.
        var caches = [UInt32](repeating: 0, count: 2 << maximumBits)
        // For each size: the hits per cache index at `1 << bits`, and the four channels of the
        // hits, 1024 counts per size.
        var hitIndexes = [UInt32](repeating: 0, count: 2 << maximumBits)
        var hitChannels = [UInt32](repeating: 0, count: (maximumBits &+ 1) &* 1024)

        caches.withMutableElementSpan { caches in
            hitIndexes.withMutableElementSpan { hitIndexes in
                hitChannels.withMutableElementSpan { hitChannels in
                    parse.forEach(pixelCount: pixels.count) { position in
                        let pixel = pixels[position]
                        let green = Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)
                        let red = Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)
                        let blue = Int(truncatingIfNeeded: pixel & 0xFF)
                        let alpha = Int(truncatingIfNeeded: pixel &>> 24)
                        plain.green[green] &+= 1
                        plain.red[red] &+= 1
                        plain.blue[blue] &+= 1
                        plain.alpha[alpha] &+= 1

                        let hash = pixel &* cacheHashMultiplier
                        var bits = 1
                        while bits <= maximumBits {
                            let slot =
                                (1 &<< bits) &+ Int(truncatingIfNeeded: hash &>> UInt32(truncatingIfNeeded: 32 &- bits))
                            if caches[slot] == pixel {
                                hitIndexes[slot] &+= 1
                                let base = bits &* 1024
                                hitChannels[base &+ green] &+= 1
                                hitChannels[base &+ 256 &+ red] &+= 1
                                hitChannels[base &+ 512 &+ blue] &+= 1
                                hitChannels[base &+ 768 &+ alpha] &+= 1
                            } else {
                                caches[slot] = pixel
                            }
                            bits &+= 1
                        }
                    } copy: { position, length, pixelDistance in
                        let lengthCode = CopyCodes.prefix(length)
                        plain.green[literalCount &+ lengthCode.symbol] &+= 1
                        let distanceCode = CopyCodes.prefix(
                            CopyCodes.distanceCode(pixelDistance, shortCodes: shortCodes)
                        )
                        plain.distance[distanceCode.symbol] &+= 1
                        guard maximumBits > 0 else { return }
                        var index = position
                        while index < position &+ length {
                            let pixel = pixels[index]
                            let hash = pixel &* cacheHashMultiplier
                            var bits = 1
                            while bits <= maximumBits {
                                caches[
                                    (1 &<< bits)
                                        &+ Int(truncatingIfNeeded: hash &>> UInt32(truncatingIfNeeded: 32 &- bits))
                                ] = pixel
                                bits &+= 1
                            }
                            index &+= 1
                        }
                    }
                }
            }
        }

        /// The histograms of the image coded with a cache of `bits` index bits.
        func histograms(_ bits: Int) -> Histograms {
            guard bits > 0 else { return plain }
            var result = Histograms(cacheBits: bits)
            let base = bits &* 1024
            for value in 0..<256 {
                result.green[value] = plain.green[value] &- hitChannels[base &+ value]
                result.red[value] = plain.red[value] &- hitChannels[base &+ 256 &+ value]
                result.blue[value] = plain.blue[value] &- hitChannels[base &+ 512 &+ value]
                result.alpha[value] = plain.alpha[value] &- hitChannels[base &+ 768 &+ value]
            }
            for symbol in literalCount..<(literalCount &+ lengthPrefixCount) {
                result.green[symbol] = plain.green[symbol]
            }
            for index in 0..<(1 << bits) {
                result.green[literalCount &+ lengthPrefixCount &+ index] = hitIndexes[(1 << bits) &+ index]
            }
            result.distance = plain.distance
            return result
        }

        let table = CostModel.log2Table
        return table.withElementSpan { table in
            func cost(_ histograms: Histograms) -> UInt64 {
                [histograms.green, histograms.red, histograms.blue, histograms.alpha].reduce(0) { total, counts in
                    total &+ counts.withElementSpan { CostModel.estimatedBits($0, table: table) }
                }
            }
            var best = (bits: 0, histograms: plain)
            var bestCost = cost(plain)
            var bits = 1
            while bits <= maximumBits {
                let candidate = histograms(bits)
                let candidateCost = cost(candidate)
                if candidateCost < bestCost {
                    bestCost = candidateCost
                    best = (bits, candidate)
                }
                bits &+= 1
            }
            return best
        }
    }
}
