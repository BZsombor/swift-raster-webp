internal import RasterWebPCore

/// The modes and levels of the macroblocks that the encoder has finished.
///
/// The probabilities at the start of the file depend on all levels, so the levels wait here until
/// the last macroblock is done. They take one byte each, and zeros after a block's last level are
/// not stored.
struct MacroblockStore {
    /// One byte for every macroblock: the luma mode in bits 0 to 2, where 4 means subblock modes,
    /// the chroma mode in bits 3 and 4, the segment in bits 5 and 6, and in bit 7 whether every
    /// level is zero. With subblock modes, 8 bytes with two modes each follow.
    private(set) var modes: [UInt8] = []

    /// For each block, the number of levels up to the last one that is not zero, then the levels
    /// after the block's first position. A level beyond one byte is stored as -128 and two bytes.
    private(set) var levels: [UInt8] = []

    /// The number of macroblocks whose levels are all zero.
    private(set) var emptyCount = 0

    /// Appends the modes of a macroblock, whose levels follow unless it is empty.
    ///
    /// - Parameter subblockModes: The modes of the 16 luma blocks, or `nil` if they share a mode.
    mutating func append(
        lumaMode: MacroblockMode,
        subblockModes: SIMD16<UInt8>?,
        chromaMode: MacroblockMode,
        segment: Int,
        isEmpty: Bool
    ) {
        let luma = subblockModes == nil ? lumaMode.rawValue : 4
        modes.append(UInt8(luma | chromaMode.rawValue << 3 | segment << 5 | (isEmpty ? 0x80 : 0)))
        if let subblockModes {
            let pairs = subblockModes.evenHalf | subblockModes.oddHalf &<< 4
            for index in 0..<8 {
                modes.append(pairs[index])
            }
        }
        if isEmpty {
            emptyCount += 1
        }
    }

    /// Appends the levels of one block, in coding order.
    @inline(always)
    mutating func appendLevels(_ block: CoefficientBlock, first: Int) {
        let count = block.significantCount
        levels.append(UInt8(truncatingIfNeeded: count))
        var position = first
        while position < count {
            let level = block[position]
            if -127...127 ~= level {
                levels.append(UInt8(truncatingIfNeeded: level))
            } else {
                levels.append(0x80)
                levels.append(UInt8(truncatingIfNeeded: level))
                levels.append(UInt8(truncatingIfNeeded: level &>> 8))
            }
            position &+= 1
        }
    }
}

/// Reads the macroblocks of a ``MacroblockStore`` in order.
struct MacroblockReader {
    private let columnCount: Int
    private var modeIndex = 0
    private var levelIndex = 0
    private var column = 0

    /// Which blocks above and to the left have a level that is not zero: bits 0 to 3 for luma,
    /// 4 and 5 for U, 6 and 7 for V, and 8 for the second-order block.
    private var nonzeroAbove: [UInt16]
    private var nonzeroLeft: UInt16 = 0

    init(columnCount: Int) {
        self.columnCount = columnCount
        nonzeroAbove = [UInt16](repeating: 0, count: columnCount)
    }

    struct Modes {
        let luma: MacroblockMode?
        let chroma: MacroblockMode
        let segment: Int
        let isEmpty: Bool

        /// The modes of the 16 luma blocks. If they share a mode, each has the one that stands for
        /// it in contexts.
        let subblocks: SIMD16<UInt8>
    }

    /// Returns the modes of the next macroblock.
    mutating func nextModes(_ modes: Span<UInt8>) -> Modes {
        let byte = Int(modes[modeIndex])
        modeIndex += 1
        let luma = MacroblockMode(rawValue: byte & 7)
        var subblocks = SIMD16<UInt8>(repeating: luma?.contextSubblockMode ?? 0)
        if luma == nil {
            for index in 0..<8 {
                let pair = modes[modeIndex + index]
                subblocks[2 * index] = pair & 15
                subblocks[2 * index + 1] = pair >> 4
            }
            modeIndex += 8
        }
        return Modes(
            luma: luma,
            chroma: MacroblockMode(rawValue: byte >> 3 & 3) ?? .dc,
            segment: byte >> 5 & 3,
            isEmpty: byte & 0x80 != 0,
            subblocks: subblocks
        )
    }

    /// Passes the branches that code the levels of a macroblock to `node`, with the index of the
    /// probability, and those with a fixed probability to `extra`.
    @inline(always)
    mutating func visitLevels(
        of modes: Modes,
        in levels: Span<UInt8>,
        node: (Int, Bool) -> Void,
        extra: (UInt32, Bool) -> Void
    ) {
        var above = nonzeroAbove[column]
        var left = nonzeroLeft

        @inline(always) func visitBlock(type: Int, first: Int, aboveBit: Int, leftBit: Int) {
            let aboveMask = 1 as UInt16 &<< UInt16(truncatingIfNeeded: aboveBit)
            let leftMask = 1 as UInt16 &<< UInt16(truncatingIfNeeded: leftBit)
            let context = (above & aboveMask != 0 ? 1 : 0) &+ (left & leftMask != 0 ? 1 : 0)
            let count = modes.isEmpty ? 0 : Int(levels[levelIndex])
            if !modes.isEmpty {
                levelIndex &+= 1
            }
            if count > 0 {
                above |= aboveMask
                left |= leftMask
            } else {
                above &= ~aboveMask
                left &= ~leftMask
            }
            var tree = ((type &* 8 &+ TokenTree.band(first)) &* 3 &+ context) &* 11
            var position = first
            var canEnd = true
            while position < count {
                if canEnd {
                    node(tree, true)
                }
                var level = Int(Int8(bitPattern: levels[levelIndex]))
                levelIndex &+= 1
                if level == -128 {
                    level = Int(Int16(truncatingIfNeeded: Int(levels[levelIndex]) | Int(levels[levelIndex &+ 1]) &<< 8))
                    levelIndex &+= 2
                }
                let magnitude = abs(level)
                TokenTree.visit(magnitude: magnitude, node: { node(tree &+ $0, $1) }, extra: extra)
                if magnitude > 0 {
                    extra(128, level < 0)
                }
                position &+= 1
                canEnd = magnitude > 0
                if position < 16 {
                    tree = ((type &* 8 &+ TokenTree.band(position)) &* 3 &+ min(magnitude, 2)) &* 11
                }
            }
            if position < 16 {
                node(tree, false)
            }
        }

        // One loop for the second-order block, 16 luma and 8 chroma blocks keeps the code small.
        var block = modes.luma == nil ? 0 : -1
        while block < 24 {
            let type: Int
            let bits: (above: Int, left: Int)
            if block < 0 {
                type = 1
                bits = (8, 8)
            } else if block < 16 {
                type = modes.luma == nil ? 3 : 0
                bits = (block & 3, block &>> 2)
            } else {
                type = 2
                let plane = block < 20 ? 4 : 6
                bits = (plane &+ block & 1, plane &+ block &>> 1 & 1)
            }
            visitBlock(type: type, first: type == 0 ? 1 : 0, aboveBit: bits.above, leftBit: bits.left)
            block &+= 1
        }
        nonzeroAbove[column] = above
        nonzeroLeft = left
    }

    /// Skips an empty macroblock that a flag in the first partition marks as such.
    mutating func skipLevels(of modes: Modes) {
        // Without a second-order block, the bit for such blocks stays as it is.
        let kept: UInt16 = modes.luma == nil ? 1 << 8 : 0
        nonzeroAbove[column] &= kept
        nonzeroLeft &= kept
    }

    /// Moves on to the next macroblock.
    mutating func advance() {
        column += 1
        if column == columnCount {
            column = 0
            nonzeroLeft = 0
        }
    }
}
