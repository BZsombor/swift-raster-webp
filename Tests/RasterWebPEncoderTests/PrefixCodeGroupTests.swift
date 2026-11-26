import Testing

@testable import RasterWebPEncoder

@Suite("Prefix code groups")
struct PrefixCodeGroupTests {
    /// Groups the pixels of an image coded without copies or a color cache.
    private func group(_ pixels: [UInt32], width: Int, blockBits: Int) -> EntropyCoder.Grouping? {
        let image = EntropyCoder.Image(
            width: width,
            pixelCount: pixels.count,
            parse: Parse(pixelCount: pixels.count),
            cacheBits: 0
        )
        let shortCodes = CopyCodes.shortDistanceCodes(width: width)
        return pixels.withUnsafeBufferPointer { pixels in
            shortCodes.withUnsafeBufferPointer { shortCodes in
                var single = EntropyCoder.Histograms(cacheBits: 0)
                unsafe image.forEachSymbol(pixels.span, shortCodes.span) { _, symbol in single.add(symbol) }
                return unsafe EntropyCoder.Grouping(
                    image,
                    pixels.span,
                    shortCodes.span,
                    single: single,
                    settings: .init(blockBits: blockBits, maximumGroups: 64, levels: 3, refines: true)
                )
            }
        }
    }

    /// The pixels of `TestImage.regions` as ARGB values.
    private func regions(width: Int, height: Int) -> [UInt32] {
        let bytes = TestImage.regions(width: width, height: height, seed: 3)
        var pixels: [UInt32] = []
        for index in 0..<width * height {
            let red = UInt32(bytes[index * 4])
            let green = UInt32(bytes[index * 4 + 1])
            let blue = UInt32(bytes[index * 4 + 2])
            let alpha = UInt32(bytes[index * 4 + 3])
            pixels.append(alpha << 24 | red << 16 | green << 8 | blue)
        }
        return pixels
    }

    @Test("Halves with different statistics get groups of their own", arguments: [2, 4, 5])
    func separatesRegions(blockBits: Int) throws {
        let width = 128
        let height = 128
        let grouping = try #require(group(regions(width: width, height: height), width: width, blockBits: blockBits))
        #expect(grouping.histograms.count >= 2)

        // No block of the top half shares a group with a block of the bottom half.
        let half = grouping.blockGroups.count / grouping.blockColumns / 2 * grouping.blockColumns
        let top = Set(grouping.blockGroups[..<half])
        let bottom = Set(grouping.blockGroups[half...])
        #expect(top.isDisjoint(with: bottom))

        // Every group is used, and its counts are those of its blocks.
        #expect(Set(grouping.blockGroups) == Set(0..<UInt32(grouping.histograms.count)))
        let total = grouping.histograms.reduce(0) { $0 + $1.alpha.reduce(0, +) }
        #expect(total == UInt32(width * height))
    }

    @Test("An image with the same statistics everywhere keeps one group")
    func keepsOneGroup() {
        var generator = SplitMix64(state: 4)
        let pixels = (0..<128 * 128).map { _ in UInt32(truncatingIfNeeded: generator.next()) }
        #expect(group(pixels, width: 128, blockBits: 4) == nil)
    }
}
