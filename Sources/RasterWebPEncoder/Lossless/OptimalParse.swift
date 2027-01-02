extension MatchFinder {
    /// How the parse that minimizes the estimated cost works.
    struct OptimalSettings {
        /// How many times the parse is repeated with the costs of the one before it.
        let iterations: Int

        /// The most chain links followed at a position.
        let chainDepth: Int

        /// How many of the 120 short distance codes are tried at every position. They are the
        /// cheapest copies, but where few different pixels repeat all the time, the chains end
        /// before they reach the rows above.
        let shortCodeCount: Int

        /// A copy at least this long is taken without looking at the positions inside it, which
        /// keeps the time linear in long runs.
        let longLength: Int
    }

    /// The number of pixels parsed at once. The costs of a block fit 32 bits.
    private static var blockLength: Int { 1 << 14 }

    /// Returns the parse with the smallest estimated cost under `costs`, the codes of a single
    /// group with a color cache of `cacheBits` index bits.
    ///
    /// Every pixel enters the color cache, whether it is a literal, a cache hit or copied, so
    /// whether a pixel is in the cache does not depend on the parse. The parse is then a
    /// shortest path through the positions of a block: a literal steps one pixel, a copy as
    /// many pixels as its length. For each length the cheapest of the copies found at a
    /// position is used. Copies do not cross the end of a block.
    static func optimalParse(
        _ pixels: Span<UInt32>,
        width: Int,
        cacheBits: Int,
        costs: EntropyCoder.CostTables,
        shortCodes: Span<UInt8>,
        settings: OptimalSettings
    ) -> Parse {
        let pixelCount = pixels.count
        var parse = Parse(pixelCount: pixelCount)
        guard pixelCount > 1 else { return parse }

        let hashBits = hashBits(pixelCount: pixelCount)
        let hashShift = UInt64(truncatingIfNeeded: 64 &- hashBits)
        let ringMask = (1 &<< ringBits) &- 1
        let linkCount = min(pixelCount, 1 &<< ringBits)
        // The chain links, then the chain heads.
        var chains = [Int32](repeating: -1, count: linkCount &+ 1 &<< hashBits)

        // The cost of reaching each position of a block, then the step that reaches it, then
        // the color cache. A step is a copy's length minus one in the low 12 bits and its
        // distance above them; a literal is 0.
        let blockLength = min(Self.blockLength, pixelCount)
        let cacheSize = cacheBits > 0 ? 1 &<< cacheBits : 0
        var state = [UInt32](repeating: 0, count: 2 &* (blockLength &+ 1) &+ cacheSize)
        let stepBase = blockLength &+ 1
        let cacheBase = 2 &* stepBase
        let cacheShift = UInt32(truncatingIfNeeded: 32 &- cacheBits)

        // The copies found at a position: their lengths, distances and distance costs.
        let candidateCapacity = settings.chainDepth &+ settings.shortCodeCount &+ 2
        var candidates = [Int](repeating: 0, count: 3 &* candidateCapacity)

        let shortDistances = (0..<settings.shortCodeCount).map { CopyCodes.distance(shortCode: $0 + 1, width: width) }

        costs.values.withElementSpan { values in
            var lengthCosts = [UInt32](repeating: 0, count: Parse.maximumLength &+ 1)
            for length in 1...Parse.maximumLength {
                let prefix = CopyCodes.prefix(length)
                lengthCosts[length] =
                    costs.lengthPrefix(prefix.symbol, values) &+ UInt32(truncatingIfNeeded: prefix.extraBitCount &<< 8)
            }
            func distanceCost(_ distance: Int) -> Int {
                let prefix = CopyCodes.prefix(CopyCodes.distanceCode(distance, shortCodes: shortCodes))
                return Int(costs.distancePrefix(prefix.symbol, values)) &+ prefix.extraBitCount &<< 8
            }

            lengthCosts.withElementSpan { lengthCosts in
                chains.withMutableElementSpan { chains in
                    state.withMutableElementSpan { state in
                        candidates.withMutableElementSpan { candidates in
                            var inserted = 0
                            /// Links every position before `end` into its chain.
                            func insert(upTo end: Int) {
                                let last = min(end, pixelCount &- 1)
                                while inserted < last {
                                    let hash = Self.hash(pixels[inserted], pixels[inserted &+ 1], hashShift)
                                    chains[inserted & ringMask] = chains[linkCount &+ hash]
                                    chains[linkCount &+ hash] = Int32(truncatingIfNeeded: inserted)
                                    inserted &+= 1
                                }
                            }

                            /// Finds the copies at `position` up to `maximumLength` pixels long,
                            /// sorted by length, each with the smallest distance cost of the
                            /// copies at least as long. Returns their number.
                            func findCopies(at position: Int, maximumLength: Int) -> Int {
                                var count = 0
                                var longest = 0
                                func add(_ length: Int, _ distance: Int) {
                                    candidates[count] = length
                                    candidates[candidateCapacity &+ count] = distance
                                    candidates[2 &* candidateCapacity &+ count] = distanceCost(distance)
                                    count &+= 1
                                    longest = max(longest, length)
                                }
                                if position >= 1 {
                                    let length = matchLength(pixels, position, position &- 1, maximumLength)
                                    if length > 0 { add(length, 1) }
                                }
                                if position >= width, width > 1 {
                                    let length = matchLength(pixels, position, position &- width, maximumLength)
                                    if length > 0 { add(length, width) }
                                }
                                for distance in shortDistances where distance <= position && longest < maximumLength {
                                    let source = position &- distance
                                    if pixels[source &+ longest] == pixels[position &+ longest] {
                                        let length = matchLength(pixels, position, source, maximumLength)
                                        if length > longest { add(length, distance) }
                                    }
                                }
                                if maximumLength >= 2, longest < maximumLength {
                                    insert(upTo: position)
                                    let hash = Self.hash(pixels[position], pixels[position &+ 1], hashShift)
                                    var candidate = Int(chains[linkCount &+ hash])
                                    var depth = 0
                                    while candidate >= 0, depth < settings.chainDepth {
                                        let distance = position &- candidate
                                        if distance > Parse.maximumDistance {
                                            break
                                        }
                                        if pixels[candidate &+ longest] == pixels[position &+ longest] {
                                            let length = matchLength(pixels, position, candidate, maximumLength)
                                            if length > longest {
                                                add(length, distance)
                                                if length == maximumLength {
                                                    break
                                                }
                                            }
                                        }
                                        let next = Int(chains[candidate & ringMask])
                                        if next >= candidate {
                                            break
                                        }
                                        candidate = next
                                        depth &+= 1
                                    }
                                }

                                // Sort by length; only the left and top copies can be out of
                                // order.
                                var index = 1
                                while index < count {
                                    var other = index
                                    while other > 0, candidates[other &- 1] > candidates[other] {
                                        for section in 0..<3 {
                                            let base = section &* candidateCapacity
                                            let swapped = candidates[base &+ other]
                                            candidates[base &+ other] = candidates[base &+ other &- 1]
                                            candidates[base &+ other &- 1] = swapped
                                        }
                                        other &-= 1
                                    }
                                    index &+= 1
                                }
                                // A length can use any copy at least as long: keep the cheapest.
                                var shorter = count &- 2
                                while shorter >= 0 {
                                    let cost = 2 &* candidateCapacity &+ shorter
                                    if candidates[cost &+ 1] < candidates[cost] {
                                        candidates[cost] = candidates[cost &+ 1]
                                        candidates[candidateCapacity &+ shorter] =
                                            candidates[candidateCapacity &+ shorter &+ 1]
                                    }
                                    shorter &-= 1
                                }
                                return count
                            }

                            var blockStart = 0
                            while blockStart < pixelCount {
                                let count = min(blockLength, pixelCount &- blockStart)
                                state[0] = 0
                                for index in 1...count {
                                    state[index] = .max
                                }

                                @inline(always) func relax(_ target: Int, _ cost: UInt32, _ step: UInt32) {
                                    if cost < state[target] {
                                        state[target] = cost
                                        state[stepBase &+ target] = step
                                    }
                                }

                                var skipsUntil = 0
                                for offset in 0..<count {
                                    let position = blockStart &+ offset
                                    let pixel = pixels[position]
                                    var literalCost: UInt32
                                    if cacheSize > 0 {
                                        let slot = Int(
                                            truncatingIfNeeded: (pixel &* EntropyCoder.cacheHashMultiplier)
                                                &>> cacheShift
                                        )
                                        if state[cacheBase &+ slot] == pixel {
                                            literalCost = costs.cost(.cacheIndex(slot), group: 0, values)
                                        } else {
                                            literalCost = costs.cost(.literal(pixel), group: 0, values)
                                            state[cacheBase &+ slot] = pixel
                                        }
                                    } else {
                                        literalCost = costs.cost(.literal(pixel), group: 0, values)
                                    }
                                    guard offset >= skipsUntil else { continue }
                                    let here = state[offset]
                                    relax(offset &+ 1, here &+ literalCost, 0)

                                    let found = findCopies(
                                        at: position,
                                        maximumLength: min(Parse.maximumLength, count &- offset)
                                    )
                                    var length = 1
                                    for index in 0..<found {
                                        let distance = candidates[candidateCapacity &+ index]
                                        let cost =
                                            here
                                            &+ UInt32(truncatingIfNeeded: candidates[2 &* candidateCapacity &+ index])
                                        let step = UInt32(truncatingIfNeeded: distance) &<< 12
                                        while length <= candidates[index] {
                                            relax(
                                                offset &+ length,
                                                cost &+ lengthCosts[length],
                                                step | UInt32(truncatingIfNeeded: length &- 1)
                                            )
                                            length &+= 1
                                        }
                                    }
                                    if length &- 1 >= settings.longLength {
                                        skipsUntil = offset &+ length &- 1
                                    }
                                }

                                // Walk back from the end, keeping each step at the position it
                                // starts from, then add the copies in order.
                                var offset = count
                                while offset > 0 {
                                    let step = state[stepBase &+ offset]
                                    offset &-= Int(truncatingIfNeeded: step & 0xFFF) &+ 1
                                    state[offset] = step
                                }
                                while offset < count {
                                    let step = state[offset]
                                    let length = Int(truncatingIfNeeded: step & 0xFFF) &+ 1
                                    let distance = Int(truncatingIfNeeded: step &>> 12)
                                    if distance != 0 {
                                        parse.addCopy(at: blockStart &+ offset, length: length, distance: distance)
                                    }
                                    offset &+= length
                                }
                                blockStart &+= count
                            }
                        }
                    }
                }
            }
        }
        return parse
    }
}
