import Testing

@testable import RasterWebPEncoder

@Suite("Optimal parse")
struct OptimalParseTests {
    /// The pixels of a test image as ARGB values.
    private static func argb(_ bytes: [UInt8]) -> [UInt32] {
        var pixels: [UInt32] = []
        for index in 0..<bytes.count / 4 {
            let red = UInt32(bytes[index * 4])
            let green = UInt32(bytes[index * 4 + 1])
            let blue = UInt32(bytes[index * 4 + 2])
            let alpha = UInt32(bytes[index * 4 + 3])
            pixels.append(alpha << 24 | red << 16 | green << 8 | blue)
        }
        return pixels
    }

    static let images: [(name: String, width: Int, pixels: [UInt32])] = [
        ("tiles", 83, argb(TestImage.tiles(width: 83, height: 61, seed: 1))),
        ("smooth", 97, argb(TestImage.smooth(width: 97, height: 81, seed: 2))),
        ("noise", 40, argb(TestImage.noise(width: 40, height: 30, seed: 3))),
        ("solid", 150, argb(TestImage.solid(width: 150, height: 100))),
        ("17 colors", 60, argb(TestImage.palette(width: 60, height: 50, colorCount: 17, seed: 4))),
    ]

    /// The histograms of the symbols of a parse.
    private func histograms(_ image: EntropyCoder.Image, _ pixels: Span<UInt32>, _ shortCodes: Span<UInt8>)
        -> EntropyCoder.Histograms
    {
        var histograms = EntropyCoder.Histograms(cacheBits: image.cacheBits)
        image.forEachSymbol(pixels, shortCodes) { _, symbol in histograms.add(symbol) }
        return histograms
    }

    /// The estimated cost of the symbols of a parse, extra bits included.
    private func cost(
        _ image: EntropyCoder.Image,
        _ pixels: Span<UInt32>,
        _ shortCodes: Span<UInt8>,
        _ costs: EntropyCoder.CostTables
    ) -> UInt64 {
        var total: UInt64 = 0
        costs.values.withUnsafeBufferPointer { values in
            image.forEachSymbol(pixels, shortCodes) { _, symbol in
                total += UInt64(unsafe costs.cost(symbol, group: 0, values.span))
                if case .copy(let length, let distanceCode) = symbol {
                    let extra = CopyCodes.prefix(length).extraBitCount + CopyCodes.prefix(distanceCode).extraBitCount
                    total += UInt64(extra << 8)
                }
            }
        }
        return total
    }

    @Test(
        "The parse is valid and costs no more than the lazy parse",
        arguments: images.indices,
        [0, 4, 10]
    )
    func beatsLazyParse(image index: Int, cacheBits: Int) {
        let (_, width, values) = Self.images[index]
        let shortCodeArray = CopyCodes.shortDistanceCodes(width: width)
        values.withUnsafeBufferPointer { buffer in
            shortCodeArray.withUnsafeBufferPointer { shortCodeBuffer in
                let pixels = unsafe buffer.span
                let shortCodes = unsafe shortCodeBuffer.span
                let lazy = MatchFinder.parse(
                    pixels,
                    width: width,
                    settings: .init(chainDepth: 16, shallowChainDepth: 1, lazy: true, minimumLength: 4)
                )
                let lazyImage = EntropyCoder.Image(
                    width: width,
                    pixelCount: values.count,
                    parse: lazy,
                    cacheBits: cacheBits
                )
                let costs = CostModel.log2Table.withUnsafeBufferPointer { table in
                    unsafe EntropyCoder.CostTables(
                        [histograms(lazyImage, pixels, shortCodes)],
                        table: table.span
                    )
                }

                for shortCodeCount in [0, 1, 120] {
                    let optimal = MatchFinder.optimalParse(
                        pixels,
                        width: width,
                        cacheBits: cacheBits,
                        costs: costs,
                        shortCodes: shortCodes,
                        settings: .init(iterations: 1, chainDepth: 16, shortCodeCount: shortCodeCount, longLength: 256)
                    )
                    var covered = 0
                    optimal.forEach(pixelCount: values.count) { position in
                        #expect(position == covered)
                        covered += 1
                    } copy: { position, length, distance in
                        #expect(position == covered)
                        #expect(distance >= 1 && distance <= position)
                        #expect(length <= Parse.maximumLength)
                        for offset in 0..<length {
                            #expect(values[position + offset] == values[position - distance + offset])
                        }
                        covered += length
                    }
                    #expect(covered == values.count)

                    let optimalImage = EntropyCoder.Image(
                        width: width,
                        pixelCount: values.count,
                        parse: optimal,
                        cacheBits: cacheBits
                    )
                    #expect(cost(optimalImage, pixels, shortCodes, costs) <= cost(lazyImage, pixels, shortCodes, costs))
                }
            }
        }
    }
}
