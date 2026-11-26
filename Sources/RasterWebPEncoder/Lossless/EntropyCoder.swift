/// Writes an entropy-coded image: its LZ77 parse, its color cache and one prefix code group
/// (RFC 9649, section 3.7).
enum EntropyCoder {
    private static var literalCount: Int { 256 }
    private static var lengthPrefixCount: Int { 24 }
    private static var distancePrefixCount: Int { 40 }
    private static var cacheHashMultiplier: UInt32 { 0x1E35_A7BD }

    /// What the entropy coder does at an effort level.
    struct Settings {
        let matches: MatchFinder.Settings

        /// The largest color cache that is considered, as a number of index bits from 0 to 10.
        let maximumCacheBits: Int
    }

    /// The counts of the five alphabets of one prefix code group.
    private struct Histograms {
        var green: [UInt32]
        var red = [UInt32](repeating: 0, count: 256)
        var blue = [UInt32](repeating: 0, count: 256)
        var alpha = [UInt32](repeating: 0, count: 256)
        var distance = [UInt32](repeating: 0, count: 40)

        init(cacheBits: Int) {
            green = [UInt32](repeating: 0, count: 256 + 24 + (cacheBits > 0 ? 1 << cacheBits : 0))
        }
    }

    /// Writes an image of `width`-pixel rows. The main image also says that it has no meta
    /// prefix codes; the images that hold the data of transforms have none by definition.
    static func write(
        _ pixels: Span<UInt32>,
        width: Int,
        isMain: Bool,
        settings: Settings,
        to writer: inout BitWriter
    ) {
        let parse = MatchFinder.parse(pixels, width: width, settings: settings.matches)
        let shortCodes = CopyCodes.shortDistanceCodes(width: width)
        let (cacheBits, histograms) = shortCodes.withElementSpan { shortCodes in
            chooseCache(pixels, parse, shortCodes: shortCodes, maximumBits: settings.maximumCacheBits)
        }
        let green = PrefixCode(counts: histograms.green)
        let red = PrefixCode(counts: histograms.red)
        let blue = PrefixCode(counts: histograms.blue)
        let alpha = PrefixCode(counts: histograms.alpha)
        let distance = PrefixCode(counts: histograms.distance)

        if cacheBits > 0 {
            writer.write(1, count: 1)
            writer.write(UInt32(cacheBits), count: 4)
        } else {
            writer.write(0, count: 1)
        }
        if isMain {
            writer.write(0, count: 1)
        }
        for code in [green, red, blue, alpha, distance] {
            code.writeDefinition(to: &writer)
        }

        var cache = [UInt32](repeating: 0, count: cacheBits > 0 ? 1 << cacheBits : 0)
        let cacheShift = UInt32(truncatingIfNeeded: 32 &- cacheBits)
        let firstCacheSymbol = literalCount &+ lengthPrefixCount
        shortCodes.withElementSpan { shortCodes in
            cache.withMutableElementSpan { cache in
                parse.forEach(pixelCount: pixels.count) { position in
                    let pixel = pixels[position]
                    if cacheBits > 0 {
                        let slot = Int(truncatingIfNeeded: (pixel &* cacheHashMultiplier) &>> cacheShift)
                        if cache[slot] == pixel {
                            green.write(firstCacheSymbol &+ slot, to: &writer)
                            return
                        }
                        cache[slot] = pixel
                    }
                    green.write(Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF), to: &writer)
                    red.write(Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF), to: &writer)
                    blue.write(Int(truncatingIfNeeded: pixel & 0xFF), to: &writer)
                    alpha.write(Int(truncatingIfNeeded: pixel &>> 24), to: &writer)
                } copy: { position, length, pixelDistance in
                    let lengthCode = CopyCodes.prefix(length)
                    green.write(literalCount &+ lengthCode.symbol, to: &writer)
                    writer.write(lengthCode.extraBits, count: lengthCode.extraBitCount)
                    let distanceCode = CopyCodes.prefix(CopyCodes.distanceCode(pixelDistance, shortCodes: shortCodes))
                    distance.write(distanceCode.symbol, to: &writer)
                    writer.write(distanceCode.extraBits, count: distanceCode.extraBitCount)
                    if cacheBits > 0 {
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
