extension EntropyCoder {
    /// The division of the main image into square blocks that each use one of several prefix
    /// code groups, which the entropy image stores (RFC 9649, section 3.7.2.2).
    ///
    /// No histogram is kept per block, so the memory grows with the number of groups:
    ///
    /// 1. Each block is described by the average cost of its green, red, blue and alpha values
    ///    under the codes of the whole image. Blocks with similar averages start in the same
    ///    group.
    /// 2. The two groups whose merge saves the most are merged, until no merge saves anything
    ///    and at most `maximumGroups` remain. A group's cost includes its codes' description.
    /// 3. Optionally, every block then moves to the group whose codes cost it the least.
    ///
    /// The grouping is kept only when its estimate beats the single group of the whole image.
    struct Grouping {
        struct Settings {
            /// The blocks are `1 << blockBits` pixels wide and high, from 2 to 9.
            let blockBits: Int

            /// The most groups.
            let maximumGroups: Int

            /// The number of levels into which each channel's average cost is divided in step 1,
            /// from 1 to 8, which gives at most `levels^4` starting groups.
            let levels: Int

            /// Whether blocks move to their cheapest group after merging.
            let refines: Bool
        }

        let blockBits: Int
        let blockColumns: Int

        /// The group of each block, in scan-line order.
        let blockGroups: [UInt32]

        /// The counts of each group.
        let histograms: [Histograms]

        /// Groups the blocks of an image, or returns `nil` when one group is estimated to be
        /// cheaper. `single` holds the counts of the whole image.
        init?(
            _ image: Image,
            _ pixels: Span<UInt32>,
            _ shortCodes: Span<UInt8>,
            single: Histograms,
            settings: Settings
        ) {
            let blockBits = settings.blockBits
            let width = image.width
            let height = image.pixelCount / max(width, 1)
            let columns = ForwardTransforms.subsampled(width, bits: blockBits)
            let blockCount = columns &* ForwardTransforms.subsampled(height, bits: blockBits)
            guard blockCount > 1 else { return nil }

            /// The block that contains a position.
            @inline(always) func block(_ position: Int) -> Int {
                let row = position / width
                let column = position &- row &* width
                return (row &>> blockBits) &* columns &+ (column &>> blockBits)
            }

            let table = CostModel.log2Table
            let result: (groups: [UInt32], histograms: [Histograms])? = table.withElementSpan { table in
                let globalCosts = CostTables([single], table: table)

                // Step 1: the average costs of each block, and the starting groups.
                var sums = [UInt32](repeating: 0, count: blockCount &* 4)
                var symbolCounts = [UInt32](repeating: 0, count: blockCount)
                var literalCounts = [UInt32](repeating: 0, count: blockCount)
                globalCosts.values.withElementSpan { costs in
                    image.forEachSymbol(pixels, shortCodes) { position, symbol in
                        let index = block(position)
                        symbolCounts[index] &+= 1
                        switch symbol {
                        case .literal(let pixel):
                            literalCounts[index] &+= 1
                            sums[index &* 4] &+= globalCosts.green(Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF), costs)
                            sums[index &* 4 &+ 1] &+= globalCosts.red(pixel, costs)
                            sums[index &* 4 &+ 2] &+= globalCosts.blue(pixel, costs)
                            sums[index &* 4 &+ 3] &+= globalCosts.alpha(pixel, costs)
                        default:
                            sums[index &* 4] &+= globalCosts.cost(symbol, group: 0, costs)
                        }
                    }
                }
                var (groups, groupCount) = Self.startingGroups(
                    levels: settings.levels,
                    sums: sums,
                    symbolCounts: symbolCounts,
                    literalCounts: literalCounts
                )

                // Step 2: merge the groups.
                var histograms = Self.countSymbols(
                    image,
                    pixels,
                    shortCodes,
                    groups: groups,
                    groupCount: groupCount,
                    block: block
                )
                let merged = Self.merge(&histograms, maximumGroups: settings.maximumGroups, table: table)
                for index in groups.indices {
                    groups[index] = merged[Int(groups[index])]
                }

                // Step 3: move every block to its cheapest group.
                if settings.refines, histograms.count > 1 {
                    let costs = CostTables(histograms, table: table)
                    groupCount = histograms.count
                    // The symbols come in scan-line order, so the costs of one row of blocks are
                    // enough: a row is settled when the first symbol of the next row comes.
                    var rowCosts = [UInt32](repeating: 0, count: columns &* groupCount)
                    var blockRow = 0
                    func settle(_ blockRow: Int) {
                        for column in 0..<columns {
                            let index = blockRow &* columns &+ column
                            let base = column &* groupCount
                            if symbolCounts[index] != 0 {
                                var best = Int(groups[index])
                                for group in 0..<groupCount where rowCosts[base &+ group] < rowCosts[base &+ best] {
                                    best = group
                                }
                                groups[index] = UInt32(truncatingIfNeeded: best)
                            }
                            for group in 0..<groupCount {
                                rowCosts[base &+ group] = 0
                            }
                        }
                    }
                    costs.values.withElementSpan { values in
                        image.forEachSymbol(pixels, shortCodes) { position, symbol in
                            let row = position / width
                            if row &>> blockBits != blockRow {
                                settle(blockRow)
                                blockRow = row &>> blockBits
                            }
                            let base = ((position &- row &* width) &>> blockBits) &* groupCount
                            for group in 0..<groupCount {
                                rowCosts[base &+ group] &+= costs.cost(symbol, group: group, values)
                            }
                        }
                    }
                    settle(blockRow)
                    // Renumber the groups that are still used, in order of first use.
                    var renumbered = [Int](repeating: -1, count: groupCount)
                    var used = 0
                    for index in groups.indices {
                        let group = Int(groups[index])
                        if renumbered[group] < 0 {
                            renumbered[group] = used
                            used &+= 1
                        }
                        groups[index] = UInt32(truncatingIfNeeded: renumbered[group])
                    }
                    histograms = Self.countSymbols(
                        image,
                        pixels,
                        shortCodes,
                        groups: groups,
                        groupCount: used,
                        block: block
                    )
                }

                // Blocks without symbols take the group of the block before them, which makes the
                // entropy image cheaper.
                for index in 1..<blockCount where symbolCounts[index] == 0 {
                    groups[index] = groups[index &- 1]
                }

                guard histograms.count > 1 else { return nil }
                var groupedCost = histograms.reduce(UInt64(0)) { $0 &+ $1.estimatedCost(table: table) }
                // The entropy image costs about one bit per block at most, after LZ77.
                groupedCost &+= UInt64(blockCount) &<< 16
                guard groupedCost < single.estimatedCost(table: table) else { return nil }
                return (groups, histograms)
            }
            guard let result else { return nil }
            self.blockBits = blockBits
            blockColumns = columns
            blockGroups = result.groups
            histograms = result.histograms
        }

        /// Puts blocks whose average costs fall into the same levels into the same group, and
        /// returns the group of each block, numbered in order of first use, and the number of
        /// groups.
        private static func startingGroups(
            levels: Int,
            sums: [UInt32],
            symbolCounts: [UInt32],
            literalCounts: [UInt32]
        ) -> (groups: [UInt32], count: Int) {
            let blockCount = symbolCounts.count
            // The average cost of each channel: green per symbol, the others per literal.
            var averages = [UInt32](repeating: 0, count: blockCount &* 4)
            var minimums = [UInt32](repeating: .max, count: 4)
            var maximums = [UInt32](repeating: 0, count: 4)
            for index in 0..<blockCount where symbolCounts[index] != 0 {
                for channel in 0..<4 {
                    let count = channel == 0 ? symbolCounts[index] : max(literalCounts[index], 1)
                    let average = sums[index &* 4 &+ channel] / count
                    averages[index &* 4 &+ channel] = average
                    minimums[channel] = min(minimums[channel], average)
                    maximums[channel] = max(maximums[channel], average)
                }
            }

            var keyGroups = [Int](repeating: -1, count: levels &* levels &* levels &* levels)
            var groups = [UInt32](repeating: 0, count: blockCount)
            var groupCount = 0
            for index in 0..<blockCount where symbolCounts[index] != 0 {
                var key = 0
                for channel in 0..<4 {
                    let range = UInt64(maximums[channel] &- minimums[channel]) &+ 1
                    let offset = UInt64(averages[index &* 4 &+ channel] &- minimums[channel])
                    key = key &* levels &+ Int(truncatingIfNeeded: offset &* UInt64(levels) / range)
                }
                if keyGroups[key] < 0 {
                    keyGroups[key] = groupCount
                    groupCount &+= 1
                }
                groups[index] = UInt32(truncatingIfNeeded: keyGroups[key])
            }
            return (groups, groupCount)
        }

        /// Counts the symbols of each group.
        private static func countSymbols(
            _ image: Image,
            _ pixels: Span<UInt32>,
            _ shortCodes: Span<UInt8>,
            groups: [UInt32],
            groupCount: Int,
            block: (Int) -> Int
        ) -> [Histograms] {
            var histograms = [Histograms](repeating: Histograms(cacheBits: image.cacheBits), count: max(groupCount, 1))
            groups.withElementSpan { groups in
                image.forEachSymbol(pixels, shortCodes) { position, symbol in
                    histograms[Int(truncatingIfNeeded: groups[block(position)])].add(symbol)
                }
            }
            return histograms
        }

        /// Merges groups greedily, the pair that saves the most first, and returns the new number
        /// of each old group. Merging continues past the point of no savings while there are more
        /// than `maximumGroups` groups.
        private static func merge(
            _ histograms: inout [Histograms],
            maximumGroups: Int,
            table: Span<UInt32>
        ) -> [UInt32] {
            let count = histograms.count
            var costs = histograms.map { Int64($0.estimatedCost(table: table)) }
            var active = [Bool](repeating: true, count: count)
            var activeCount = count
            // The change of the total cost when two groups merge, for each pair with `i < j`.
            var deltas = [Int64](repeating: 0, count: count &* count)
            func delta(_ first: Int, _ second: Int) -> Int64 {
                Int64(mergedCost(histograms[first], histograms[second], table: table)) &- costs[first] &- costs[second]
            }
            for first in 0..<count {
                for second in (first &+ 1)..<max(count, first &+ 1) {
                    deltas[first &* count &+ second] = delta(first, second)
                }
            }

            var target = Array(0..<count)
            while activeCount > 1 {
                var best: (first: Int, second: Int)?
                var bestDelta = Int64.max
                for first in 0..<count where active[first] {
                    for second in (first &+ 1)..<count where active[second] {
                        let value = deltas[first &* count &+ second]
                        if value < bestDelta {
                            bestDelta = value
                            best = (first, second)
                        }
                    }
                }
                guard let (first, second) = best, bestDelta < 0 || activeCount > maximumGroups else { break }

                histograms[first].add(histograms[second])
                costs[first] = Int64(histograms[first].estimatedCost(table: table))
                active[second] = false
                activeCount &-= 1
                for index in 0..<count where target[index] == second {
                    target[index] = first
                }
                for other in 0..<count where active[other] && other != first {
                    let pair = min(first, other) &* count &+ max(first, other)
                    deltas[pair] = delta(min(first, other), max(first, other))
                }
            }

            // Number the remaining groups in order, and keep only their histograms.
            var numbers = [UInt32](repeating: 0, count: count)
            var next: UInt32 = 0
            for index in 0..<count where active[index] {
                numbers[index] = next
                next &+= 1
            }
            histograms = histograms.indices.filter { active[$0] }.map { histograms[$0] }
            return target.map { numbers[$0] }
        }

        /// The estimated cost of two groups merged into one.
        private static func mergedCost(_ first: Histograms, _ second: Histograms, table: Span<UInt32>) -> UInt64 {
            func cost(_ a: [UInt32], _ b: [UInt32]) -> UInt64 {
                a.withElementSpan { a in
                    b.withElementSpan { b in CostModel.estimatedCost(a, plus: b, table: table) }
                }
            }
            return cost(first.green, second.green) &+ cost(first.red, second.red) &+ cost(first.blue, second.blue)
                &+ cost(first.alpha, second.alpha) &+ cost(first.distance, second.distance)
        }
    }

    /// The estimated cost of every symbol under the codes of one or more groups, in bits with 8
    /// fraction bits. Each group's tables are its green, red, blue, alpha and distance costs.
    struct CostTables {
        let values: [UInt32]
        private let greenCount: Int
        private let groupSize: Int

        init(_ histograms: [Histograms], table: Span<UInt32>) {
            greenCount = histograms[0].green.count
            groupSize = greenCount &+ 3 &* 256 &+ 40
            var values: [UInt32] = []
            values.reserveCapacity(groupSize &* histograms.count)
            for group in histograms {
                for counts in [group.green, group.red, group.blue, group.alpha, group.distance] {
                    let total = counts.reduce(UInt32(0), &+)
                    // A symbol the group never uses would need a longer code than any it has.
                    let totalLog = total == 0 ? 20 << 16 : CostModel.log2(total, table: table)
                    for count in counts {
                        let cost = count == 0 ? totalLog &+ 8 << 16 : totalLog &- CostModel.log2(count, table: table)
                        values.append(cost &>> 8)
                    }
                }
            }
            self.values = values
        }

        @inline(always)
        func green(_ symbol: Int, _ values: Span<UInt32>) -> UInt32 {
            values[symbol]
        }

        @inline(always)
        func red(_ pixel: UInt32, _ values: Span<UInt32>) -> UInt32 {
            values[greenCount &+ Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)]
        }

        @inline(always)
        func blue(_ pixel: UInt32, _ values: Span<UInt32>) -> UInt32 {
            values[greenCount &+ 256 &+ Int(truncatingIfNeeded: pixel & 0xFF)]
        }

        @inline(always)
        func alpha(_ pixel: UInt32, _ values: Span<UInt32>) -> UInt32 {
            values[greenCount &+ 512 &+ Int(truncatingIfNeeded: pixel &>> 24)]
        }

        /// The cost of a length prefix symbol under the first group's codes.
        @inline(always)
        func lengthPrefix(_ symbol: Int, _ values: Span<UInt32>) -> UInt32 {
            values[literalCount &+ symbol]
        }

        /// The cost of a distance prefix symbol under the first group's codes.
        @inline(always)
        func distancePrefix(_ symbol: Int, _ values: Span<UInt32>) -> UInt32 {
            values[greenCount &+ 768 &+ symbol]
        }

        /// The cost of a symbol under one group's codes, without the extra bits of copies, which
        /// are the same for every group.
        @inline(always)
        func cost(_ symbol: Symbol, group: Int, _ values: Span<UInt32>) -> UInt32 {
            let base = group &* groupSize
            switch symbol {
            case .literal(let pixel):
                return values[base &+ Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)]
                    &+ values[base &+ greenCount &+ Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)]
                    &+ values[base &+ greenCount &+ 256 &+ Int(truncatingIfNeeded: pixel & 0xFF)]
                    &+ values[base &+ greenCount &+ 512 &+ Int(truncatingIfNeeded: pixel &>> 24)]
            case .cacheIndex(let index):
                return values[base &+ literalCount &+ lengthPrefixCount &+ index]
            case .copy(let length, let distanceCode):
                return values[base &+ literalCount &+ CopyCodes.prefix(length).symbol]
                    &+ values[base &+ greenCount &+ 768 &+ CopyCodes.prefix(distanceCode).symbol]
            }
        }
    }
}
