internal import RasterWebPCore

/// The tokens that code the quantized levels of a block. RFC 6386, section 13.
enum TokenTree {
    /// The number of probabilities: 4 block types, 8 bands, 3 contexts and 11 tree nodes.
    static var probabilityCount: Int { 4 * 8 * 3 * 11 }

    /// The band of each coefficient position, section 13.3.
    @inline(always)
    static func band(_ position: Int) -> Int {
        // 0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6 and 7, four bits each.
        Int(truncatingIfNeeded: 0x7666_6666_6546_3210 as UInt64 &>> UInt64(truncatingIfNeeded: position &* 4)) & 15
    }

    /// Passes the branches that code a level to `node`, with the number of the tree node, and the
    /// ones with fixed probabilities to `extra`, with the probability. Neither gets the branch
    /// that tells whether the block ends, or the sign.
    @inline(always)
    static func visit(magnitude: Int, node: (Int, Bool) -> Void, extra: (UInt32, Bool) -> Void) {
        node(1, magnitude > 0)
        guard magnitude > 0 else { return }
        node(2, magnitude > 1)
        guard magnitude > 1 else { return }
        node(3, magnitude > 4)
        guard magnitude > 4 else {
            node(4, magnitude > 2)
            if magnitude > 2 {
                node(5, magnitude > 3)
            }
            return
        }

        // Larger levels fall into categories that start at 5, 7, 11, 19, 35 and 67.
        @inline(always) func bits(_ value: Int, _ probabilities: UInt32...) {
            for (index, probability) in probabilities.enumerated() {
                extra(probability, value >> (probabilities.count - 1 - index) & 1 == 1)
            }
        }
        node(6, magnitude > 10)
        guard magnitude > 10 else {
            node(7, magnitude > 6)
            if magnitude > 6 {
                bits(magnitude - 7, 165, 145)
            } else {
                bits(magnitude - 5, 159)
            }
            return
        }
        node(8, magnitude > 34)
        if magnitude > 34 {
            node(10, magnitude > 66)
            if magnitude > 66 {
                bits(magnitude - 67, 254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129)
            } else {
                bits(magnitude - 35, 180, 157, 141, 134, 130)
            }
        } else {
            node(9, magnitude > 18)
            if magnitude > 18 {
                bits(magnitude - 19, 176, 155, 140, 135)
            } else {
                bits(magnitude - 11, 173, 148, 140)
            }
        }
    }
}

/// The cost of booleans in 1/256 bits.
enum BooleanCost {
    /// The cost of a `false` for every probability, and of a `true` at 256 minus the probability.
    static let table: [UInt16] = (0...256).map { probability in
        // A probability of 0 does not occur.
        probability == 0 ? 0 : UInt16((8 << 16 - CostModel.log2Table[probability]) >> 8)
    }

    @inline(always)
    static func cost(_ bit: Bool, probability: Int, table: Span<UInt16>) -> Int {
        Int(table[bit ? 256 &- probability : probability])
    }
}

/// The cost of every level at every position, for a set of token probabilities.
struct TokenCosts {
    /// The costs grouped by block type, position and context.
    ///
    /// Besides the format's contexts, which count from 0 to 2 how large the neighboring levels
    /// are, context 3 stands for the position after a zero. It has the probabilities of context 0,
    /// but no branch for the end of the block, because the block cannot end there.
    let table: [UInt16]

    /// The context of the position after a zero.
    static var afterZero: Int { 3 }

    /// Larger levels cost about as much as this one, because their extra bits are nearly random.
    private static var largestLevel: Int { 67 }

    /// The entry of a group with the cost of ending the block.
    private static var end: Int { largestLevel + 1 }
    private static var groupSize: Int { largestLevel + 2 }

    init(probabilities: [UInt8]) {
        let booleanCosts = BooleanCost.table
        var table = [UInt16](repeating: 0, count: 4 * 16 * 4 * Self.groupSize)
        booleanCosts.withElementSpan { booleanCosts in
            for type in 0..<4 {
                for position in 0..<16 {
                    for context in 0..<4 {
                        let formatContext = context == Self.afterZero ? 0 : context
                        let tree = ((type * 8 + TokenTree.band(position)) * 3 + formatContext) * 11
                        let group = Self.group(type: type, position: position, context: context)
                        func cost(_ node: Int, _ bit: Bool) -> Int {
                            BooleanCost.cost(bit, probability: Int(probabilities[tree + node]), table: booleanCosts)
                        }
                        table[group + Self.end] = UInt16(cost(0, false))
                        let start = context == Self.afterZero ? 0 : cost(0, true)
                        for level in 0...Self.largestLevel {
                            // The sign takes one bit.
                            var total = start + (level > 0 ? 256 : 0)
                            TokenTree.visit(magnitude: level) { node, bit in
                                total += cost(node, bit)
                            } extra: { probability, bit in
                                total += BooleanCost.cost(bit, probability: Int(probability), table: booleanCosts)
                            }
                            table[group + level] = UInt16(total)
                        }
                    }
                }
            }
        }
        self.table = table
    }

    @inline(always)
    private static func group(type: Int, position: Int, context: Int) -> Int {
        ((type &* 16 &+ position) &* 4 &+ context) &* groupSize
    }

    /// The context that follows a level.
    @inline(always)
    static func context(after magnitude: Int) -> Int {
        magnitude == 0 ? afterZero : magnitude == 1 ? 1 : 2
    }

    @inline(always)
    static func cost(
        ofLevel magnitude: Int,
        type: Int,
        position: Int,
        context: Int,
        table: Span<UInt16>
    ) -> Int {
        Int(table[group(type: type, position: position, context: context) &+ min(magnitude, largestLevel)])
    }

    @inline(always)
    static func costOfEnd(type: Int, position: Int, context: Int, table: Span<UInt16>) -> Int {
        Int(table[group(type: type, position: position, context: context) &+ end])
    }

    /// The cost of a block whose levels are in coding order.
    @inline(always)
    static func cost(
        _ levels: CoefficientBlock,
        type: Int,
        first: Int,
        context: Int,
        table: Span<UInt16>
    ) -> Int {
        let count = levels.significantCount
        let magnitudes = levels.magnitudes
        var total = 0
        var context = context
        var position = first
        while position < count {
            let magnitude = Int(magnitudes[position])
            total &+= cost(ofLevel: magnitude, type: type, position: position, context: context, table: table)
            context = Self.context(after: magnitude)
            position &+= 1
        }
        if position < 16 {
            total &+= costOfEnd(type: type, position: position, context: context, table: table)
        }
        return total
    }
}
