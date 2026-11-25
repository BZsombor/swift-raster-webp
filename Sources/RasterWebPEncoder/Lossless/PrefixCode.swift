/// A canonical prefix code built from symbol counts, as VP8L stores it (RFC 9649, section 3.7.2).
///
/// The code lengths are optimal for the counts among codes of at most `limit` bits. A code with
/// one used symbol writes no bits for it, which is how decoders read a code with one leaf. A
/// code with no used symbols is stored as a code for symbol 0, because a code must have a leaf.
struct PrefixCode {
    /// The longest code that VP8L allows for symbols.
    static var maximumLength: Int { 15 }

    /// The longest code that VP8L allows in the code length code.
    static var maximumCodeLengthCodeLength: Int { 7 }

    /// For each symbol, its code bit-reversed for writing in the low 16 bits and its length above.
    private(set) var entries: [UInt32]

    /// The length of each symbol's code, or 0 for an unused symbol.
    let lengths: [UInt8]

    /// The symbols of a code that the simple form can describe: at most two, all below 256.
    private let simpleSymbols: [Int]?

    /// Builds a code for the symbols `0..<counts.count`.
    init(counts: [UInt32], limit: Int = PrefixCode.maximumLength) {
        var used: [Int] = []
        for symbol in counts.indices where counts[symbol] != 0 {
            used.append(symbol)
            if used.count > 2 { break }
        }
        simpleSymbols = used.count <= 2 && used.allSatisfy { $0 < 256 } ? (used.isEmpty ? [0] : used) : nil

        var lengths = Self.codeLengths(counts, limit: limit)
        if used.isEmpty {
            lengths[0] = 1
        }
        self.lengths = lengths
        entries = Self.canonicalEntries(lengths)
        if used.count <= 1 {
            // One leaf: decoders return the symbol without reading a bit.
            entries[used.first ?? 0] = 0
        }
    }

    /// Writes the code of `symbol`.
    @inline(always)
    func write(_ symbol: Int, to writer: inout BitWriter) {
        let entry = entries[symbol]
        writer.write(entry & 0xFFFF, count: Int(truncatingIfNeeded: entry &>> 16))
    }

    // MARK: - Code lengths

    /// Returns optimal code lengths of at most `limit` bits for the counts.
    ///
    /// An ordinary Huffman tree is optimal when it is shallow enough, which is the usual case.
    /// Otherwise the package-merge algorithm finds the best code within the limit.
    static func codeLengths(_ counts: [UInt32], limit: Int) -> [UInt8] {
        var lengths = [UInt8](repeating: 0, count: counts.count)

        // The used symbols in ascending order of count. Ties go to the smaller symbol, which
        // makes the result the same on every platform.
        let symbols = counts.indices.filter { counts[$0] != 0 }.sorted {
            (counts[$0], $0) < (counts[$1], $1)
        }
        guard symbols.count > 1 else {
            if let symbol = symbols.first {
                lengths[symbol] = 1
            }
            return lengths
        }

        let weights = symbols.map { UInt64(counts[$0]) }
        var ranked = huffmanLengths(weights)
        if ranked.contains(where: { $0 > limit }) {
            ranked = packageMergeLengths(weights, limit: limit)
        }
        for (rank, symbol) in symbols.enumerated() {
            lengths[symbol] = UInt8(truncatingIfNeeded: ranked[rank])
        }
        return lengths
    }

    /// Returns the depth of each leaf of a Huffman tree for weights in ascending order.
    ///
    /// The tree is built with two queues: the sorted leaves, and the internal nodes, which are
    /// created in ascending order of weight. Ties take the leaf first.
    private static func huffmanLengths(_ weights: [UInt64]) -> [Int] {
        let leafCount = weights.count
        var nodeWeights = [UInt64](repeating: 0, count: leafCount - 1)
        var leafParents = [Int](repeating: 0, count: leafCount)
        var nodeParents = [Int](repeating: 0, count: leafCount - 1)
        var nextLeaf = 0
        var nextNode = 0

        for node in 0..<(leafCount - 1) {
            var weight: UInt64 = 0
            for _ in 0..<2 {
                if nextLeaf < leafCount, nextNode == node || weights[nextLeaf] <= nodeWeights[nextNode] {
                    weight += weights[nextLeaf]
                    leafParents[nextLeaf] = node
                    nextLeaf += 1
                } else {
                    weight += nodeWeights[nextNode]
                    nodeParents[nextNode] = node
                    nextNode += 1
                }
            }
            nodeWeights[node] = weight
        }

        // The last node is the root. Every node's parent was created after it.
        var nodeDepths = [Int](repeating: 0, count: leafCount - 1)
        for node in stride(from: leafCount - 3, through: 0, by: -1) {
            nodeDepths[node] = nodeDepths[nodeParents[node]] + 1
        }
        return leafParents.map { nodeDepths[$0] + 1 }
    }

    /// Returns optimal code lengths of at most `limit` bits for weights in ascending order,
    /// with the package-merge algorithm.
    ///
    /// Each of the `limit` lists merges the leaves with the pairs of the previous list. A
    /// leaf's code length is the number of lists in which it is selected, starting from the
    /// first `2n - 2` items of the last list. The selected packages of a list are always made
    /// from a prefix of the previous list, so only each item's kind needs to be kept.
    private static func packageMergeLengths(_ weights: [UInt64], limit: Int) -> [Int] {
        let leafCount = weights.count
        let listCapacity = 2 * leafCount
        // For every list item: the rank of a leaf, or -1 for a package.
        var kinds = [Int16](repeating: 0, count: limit * listCapacity)
        var listCounts = [Int](repeating: 0, count: limit)

        for rank in 0..<leafCount {
            kinds[rank] = Int16(truncatingIfNeeded: rank)
        }
        listCounts[0] = leafCount
        var previous = weights
        var current: [UInt64] = []
        current.reserveCapacity(listCapacity)

        for level in 1..<limit {
            current.removeAll(keepingCapacity: true)
            let base = level * listCapacity
            var leaf = 0
            var pair = 0
            let pairCount = previous.count / 2
            while leaf < leafCount || pair < pairCount {
                let packageWeight = pair < pairCount ? previous[2 * pair] + previous[2 * pair + 1] : UInt64.max
                if leaf < leafCount, weights[leaf] <= packageWeight {
                    kinds[base + current.count] = Int16(truncatingIfNeeded: leaf)
                    current.append(weights[leaf])
                    leaf += 1
                } else {
                    kinds[base + current.count] = -1
                    current.append(packageWeight)
                    pair += 1
                }
            }
            listCounts[level] = current.count
            swap(&previous, &current)
        }

        var lengths = [Int](repeating: 0, count: leafCount)
        var selected = 2 * leafCount - 2
        for level in stride(from: limit - 1, through: 0, by: -1) {
            let base = level * listCapacity
            var packages = 0
            for item in 0..<min(selected, listCounts[level]) {
                let kind = Int(kinds[base + item])
                if kind >= 0 {
                    lengths[kind] += 1
                } else {
                    packages += 1
                }
            }
            selected = 2 * packages
        }
        return lengths
    }

    /// Assigns canonical codes: shorter codes first, and in symbol order within a length.
    private static func canonicalEntries(_ lengths: [UInt8]) -> [UInt32] {
        var lengthCounts = [Int](repeating: 0, count: maximumLength + 1)
        for length in lengths where length != 0 {
            lengthCounts[Int(length)] += 1
        }
        var nextCodes = [Int](repeating: 0, count: maximumLength + 1)
        var code = 0
        for length in 1...maximumLength {
            code = (code + lengthCounts[length - 1]) << 1
            nextCodes[length] = code
        }

        var entries = [UInt32](repeating: 0, count: lengths.count)
        for symbol in lengths.indices where lengths[symbol] != 0 {
            let length = Int(lengths[symbol])
            let code = nextCodes[length]
            nextCodes[length] += 1
            entries[symbol] = UInt32(reversed(code, length: length)) | UInt32(length) << 16
        }
        return entries
    }

    /// Reverses the order of the low `length` bits of `code`.
    private static func reversed(_ code: Int, length: Int) -> Int {
        var result = 0
        var remaining = code
        for _ in 0..<length {
            result = result << 1 | remaining & 1
            remaining >>= 1
        }
        return result
    }

    // MARK: - Writing the code

    /// Writes the code's description, from which a decoder rebuilds the same code.
    func writeDefinition(to writer: inout BitWriter) {
        if let symbols = simpleSymbols {
            Self.writeSimpleDefinition(symbols, to: &writer)
        } else {
            writeNormalDefinition(to: &writer)
        }
    }

    /// Writes a code of one or two symbols below 256: the symbols, each with a 1-bit code
    /// when there are two.
    private static func writeSimpleDefinition(_ symbols: [Int], to writer: inout BitWriter) {
        writer.write(1, count: 1)
        writer.write(UInt32(symbols.count - 1), count: 1)
        if symbols[0] <= 1 {
            writer.write(0, count: 1)
            writer.write(UInt32(symbols[0]), count: 1)
        } else {
            writer.write(1, count: 1)
            writer.write(UInt32(symbols[0]), count: 8)
        }
        if symbols.count == 2 {
            writer.write(UInt32(symbols[1]), count: 8)
        }
    }

    /// Writes the code lengths, run-length coded with the code length code.
    private func writeNormalDefinition(to writer: inout BitWriter) {
        let alphabetSize = lengths.count
        let used = (lengths.lastIndex { $0 != 0 } ?? 0) + 1

        // A `max_symbol` value stops reading before the trailing zeros. It counts tokens and
        // must be at least 2, so a description of one token covers the whole alphabet instead.
        var tokens = Self.tokens(lengths[0..<used])
        let usesMaximumSymbol = used < alphabetSize && tokens.count >= 2
        if !usesMaximumSymbol, used < alphabetSize {
            tokens = Self.tokens(lengths[...])
        }

        var tokenCounts = [UInt32](repeating: 0, count: 19)
        for token in tokens {
            tokenCounts[Int(token.symbol)] += 1
        }
        let codeLengthCode = PrefixCode(counts: tokenCounts, limit: Self.maximumCodeLengthCodeLength)

        writer.write(0, count: 1)
        let order = LosslessTables.codeLengthCodeOrder
        let storedCount = max(4, (order.lastIndex { codeLengthCode.lengths[$0] != 0 } ?? 0) + 1)
        writer.write(UInt32(storedCount - 4), count: 4)
        for index in 0..<storedCount {
            // A code length code with one used symbol is still described by its length 1.
            writer.write(UInt32(codeLengthCode.lengths[order[index]]), count: 3)
        }

        if usesMaximumSymbol {
            let value = tokens.count - 2
            var lengthCode = 0
            while value >= 1 << (2 + 2 * lengthCode) {
                lengthCode += 1
            }
            writer.write(1, count: 1)
            writer.write(UInt32(lengthCode), count: 3)
            writer.write(UInt32(value), count: 2 + 2 * lengthCode)
        } else {
            writer.write(0, count: 1)
        }

        for token in tokens {
            codeLengthCode.write(Int(token.symbol), to: &writer)
            switch token.symbol {
            case 16: writer.write(UInt32(token.extra), count: 2)
            case 17: writer.write(UInt32(token.extra), count: 3)
            case 18: writer.write(UInt32(token.extra), count: 7)
            default: break
            }
        }
    }

    /// One symbol of the code length code and its extra bits.
    private struct Token {
        let symbol: UInt8
        let extra: UInt8
    }

    /// Splits code lengths into literal lengths and the repeat codes 16, 17 and 18.
    ///
    /// Code 16 repeats the previous nonzero length, which starts as 8, 3 to 6 times. Code 17
    /// writes 3 to 10 zeros and code 18 writes 11 to 138.
    private static func tokens(_ lengths: ArraySlice<UInt8>) -> [Token] {
        var tokens: [Token] = []
        var previous: UInt8 = 8
        var index = lengths.startIndex
        while index < lengths.endIndex {
            let length = lengths[index]
            var run = 1
            while index + run < lengths.endIndex, lengths[index + run] == length {
                run += 1
            }
            index += run

            if length == 0 {
                while run >= 11 {
                    let count = min(run, 138)
                    tokens.append(Token(symbol: 18, extra: UInt8(count - 11)))
                    run -= count
                }
                if run >= 3 {
                    tokens.append(Token(symbol: 17, extra: UInt8(run - 3)))
                    run = 0
                }
            } else {
                if length != previous {
                    tokens.append(Token(symbol: length, extra: 0))
                    previous = length
                    run -= 1
                }
                while run >= 3 {
                    let count = min(run, 6)
                    tokens.append(Token(symbol: 16, extra: UInt8(count - 3)))
                    run -= count
                }
            }
            for _ in 0..<run {
                tokens.append(Token(symbol: length, extra: 0))
            }
        }
        return tokens
    }
}
