import Testing

@testable import RasterWebPEncoder

@Suite("Prefix codes")
struct PrefixCodeTests {
    /// The Kraft sum of the code lengths, scaled so that a complete code sums to `1 << 15`.
    private func kraftSum(_ lengths: [UInt8]) -> Int {
        lengths.filter { $0 != 0 }.reduce(0) { $0 + 1 << (15 - Int($1)) }
    }

    @Test("Ordinary counts give a complete Huffman code")
    func ordinaryCounts() {
        let lengths = PrefixCode.codeLengths([5, 9, 12, 13, 16, 45], limit: 15)
        #expect(lengths == [4, 4, 3, 3, 3, 1])
        #expect(kraftSum(lengths) == 1 << 15)
    }

    @Test("Skewed counts stay within the limit and the code stays complete")
    func skewedCounts() {
        // Fibonacci counts make a Huffman tree as deep as the number of symbols.
        var counts: [UInt32] = [1, 1]
        while counts.count < 30 { counts.append(counts[counts.count - 1] + counts[counts.count - 2]) }
        for limit in [7, 15] {
            let lengths = PrefixCode.codeLengths(counts, limit: limit)
            #expect(lengths.allSatisfy { $0 >= 1 && $0 <= limit })
            #expect(kraftSum(lengths) == 1 << 15)
            // A more frequent symbol never gets a longer code.
            #expect(zip(lengths, lengths.dropFirst()).allSatisfy { $0 >= $1 })
        }
    }

    @Test("One used symbol writes no bits, and an unused alphabet still has a code")
    func fewSymbols() {
        let single = PrefixCode(counts: [0, 0, 7, 0])
        #expect(single.lengths == [0, 0, 1, 0])
        #expect(single.entries[2] == 0)

        let empty = PrefixCode(counts: [0, 0, 0])
        #expect(empty.lengths == [1, 0, 0])
        #expect(empty.entries[0] == 0)

        let two = PrefixCode(counts: [0, 3, 0, 9])
        #expect(two.lengths == [0, 1, 0, 1])
    }

    @Test("Canonical codes are bit-reversed for writing")
    func canonicalCodes() {
        // Lengths 1, 2, 3, 3 give the codes 0, 10, 110 and 111.
        let code = PrefixCode(counts: [8, 4, 2, 2])
        #expect(code.lengths == [1, 2, 3, 3])
        #expect(code.entries.map { $0 & 0xFFFF } == [0b0, 0b01, 0b011, 0b111])
    }
}
