internal import RasterWebPCore

/// The trees that code prediction modes in key frames. RFC 6386, section 11.
enum ModeTree {
    /// Passes the branches that code the luma mode to `write`, with their probabilities.
    /// `nil` stands for subblock modes.
    @inline(always)
    static func visitLuma(_ mode: MacroblockMode?, write: (Bool, UInt32) -> Void) {
        write(mode != nil, 145)
        guard let mode else { return }
        write(mode == .horizontal || mode == .trueMotion, 156)
        switch mode {
        case .dc: write(false, 163)
        case .vertical: write(true, 163)
        case .horizontal: write(false, 128)
        case .trueMotion: write(true, 128)
        }
    }

    @inline(always)
    static func visitChroma(_ mode: MacroblockMode, write: (Bool, UInt32) -> Void) {
        write(mode != .dc, 142)
        guard mode != .dc else { return }
        write(mode != .vertical, 114)
        guard mode != .vertical else { return }
        write(mode == .trueMotion, 183)
    }

    /// Passes the branches that code a subblock mode to `write`, with the number of the tree node.
    @inline(always)
    static func visitSubblock(_ mode: Int, write: (Bool, Int) -> Void) {
        for node in 0..<3 {
            write(mode != node, node)
            if mode == node { return }
        }
        let isDiagonal = mode == 4 || mode >= 7
        write(isDiagonal, 3)
        guard isDiagonal else {
            write(mode != 3, 4)
            if mode != 3 {
                write(mode == 6, 5)
            }
            return
        }
        write(mode != 4, 6)
        guard mode != 4 else { return }
        write(mode != 7, 7)
        guard mode != 7 else { return }
        write(mode == 9, 8)
    }

    /// Where the probabilities of the nodes start, which depend on the neighboring modes.
    @inline(always)
    static func subblockProbabilities(above: Int, left: Int) -> Int {
        (above &* 10 &+ left) &* 9
    }
}

extension MacroblockMode {
    /// The cost of the mode in 1/256 bits.
    var lumaCost: Int { Self.cost { ModeTree.visitLuma(self, write: $0) } }
    var chromaCost: Int { Self.cost { ModeTree.visitChroma(self, write: $0) } }

    /// The cost of announcing subblock modes.
    static var subblockModesCost: Int { cost { ModeTree.visitLuma(nil, write: $0) } }

    private static func cost(_ visit: ((Bool, UInt32) -> Void) -> Void) -> Int {
        BooleanCost.table.withElementSpan { table in
            var total = 0
            visit { bit, probability in
                total += BooleanCost.cost(bit, probability: Int(probability), table: table)
            }
            return total
        }
    }
}

/// The cost of every subblock mode in 1/256 bits, for each pair of neighboring modes.
enum SubblockModeCosts {
    static let table: [UInt16] = {
        var result: [UInt16] = []
        let probabilities = VP8Tables.keyFrameSubblockModeProbabilities
        BooleanCost.table.withElementSpan { table in
            for above in 0..<10 {
                for left in 0..<10 {
                    let base = ModeTree.subblockProbabilities(above: above, left: left)
                    for mode in 0..<IntraPrediction.subblockModeCount {
                        var total = 0
                        ModeTree.visitSubblock(mode) { bit, node in
                            total += BooleanCost.cost(bit, probability: Int(probabilities[base + node]), table: table)
                        }
                        result.append(UInt16(total))
                    }
                }
            }
        }
        return result
    }()

    /// Where the costs for a pair of neighboring modes start.
    @inline(always)
    static func group(above: Int, left: Int) -> Int {
        (above &* 10 &+ left) &* IntraPrediction.subblockModeCount
    }
}
