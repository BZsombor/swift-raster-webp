import Foundation
import Testing

@testable import RasterWebPDecoder
@testable import RasterWebPEncoder

/// The forward transforms, each checked against the decoder's inverse transform.
@Suite("Forward transforms")
struct TransformTests {
    static let sizes = [(1, 1), (1, 7), (7, 1), (13, 11), (37, 5), (64, 33)]

    /// A smooth image whose channels follow green, so every transform has something to remove.
    static func smoothPixels(width: Int, height: Int, seed: UInt64) -> [UInt32] {
        var generator = SplitMix64(state: seed)
        var pixels: [UInt32] = []
        for y in 0..<height {
            for x in 0..<width {
                let green = UInt32((x * 3 + y * 5) & 0xFF)
                let red = (green &* 3 / 2 &+ UInt32(generator.next(below: 4))) & 0xFF
                let blue = (green / 2 &+ red / 4 &+ UInt32(generator.next(below: 3))) & 0xFF
                let alpha = UInt32(255 - (x & 0x3F))
                pixels.append(alpha << 24 | red << 16 | green << 8 | blue)
            }
        }
        return pixels
    }

    @Test("Subtracting is the inverse of adding, in every channel")
    func subtraction() {
        var generator = SplitMix64(state: 5)
        for _ in 0..<10_000 {
            let a = UInt32(truncatingIfNeeded: generator.next())
            let b = UInt32(truncatingIfNeeded: generator.next())
            #expect(Pixel.add(Pixel.subtract(a, b), b) == a)
            #expect(InverseTransforms.add(Pixel.subtract(a, b), b) == a)
        }
    }

    @Test("The fixed-point logarithm is close to the exact one")
    func logarithm() {
        let table = CostModel.log2Table
        table.withElementSpan { table in
            for value: UInt32 in [1, 2, 3, 100, 1000, 4095, 4096, 4097, 65_535, 1_000_000, 268_402_689, .max] {
                let estimate = Double(CostModel.log2(value, table: table)) / 65536
                #expect(abs(estimate - Foundation.log2(Double(value))) < 0.0005, "\(value)")
            }
        }
    }

    @Test("Every predictor mode is reversed by the decoder", arguments: 0...13, [2, 3, 5])
    func predictor(mode: Int, blockBits: Int) {
        for (width, height) in Self.sizes {
            let original = Self.smoothPixels(width: width, height: height, seed: UInt64(mode))
            var pixels = original
            let modes = pixels.withMutableElementSpan { span in
                ForwardTransforms.applyPredictor(
                    to: &span,
                    width: width,
                    height: height,
                    blockBits: blockBits,
                    modes: [UInt32(mode)],
                    modePrice: 0
                )
            }
            modes.withElementSpan { modes in
                pixels.withMutableElementSpan { span in
                    InverseTransforms.addPredictions(
                        to: &span,
                        width: width,
                        height: height,
                        blockBits: blockBits,
                        blockColumns: ForwardTransforms.subsampled(width, bits: blockBits),
                        modes: modes
                    )
                }
            }
            #expect(pixels == original, "\(width)×\(height)")
        }
    }

    @Test("Chosen predictor modes are reversed by the decoder", arguments: [0, 6])
    func chosenModes(modePrice: Int) {
        // Random rows on the left, which predict best from the left, and random columns on the
        // right, which predict best from above.
        var generator = SplitMix64(state: 7)
        let rows = (0..<45).map { _ in UInt32(truncatingIfNeeded: generator.next()) }
        let columns = (0..<70).map { _ in UInt32(truncatingIfNeeded: generator.next()) }
        var original: [UInt32] = []
        for y in 0..<45 {
            for x in 0..<70 {
                original.append(x < 35 ? rows[y] : columns[x])
            }
        }
        var pixels = original
        let modes = pixels.withMutableElementSpan { span in
            ForwardTransforms.applyPredictor(
                to: &span,
                width: 70,
                height: 45,
                blockBits: 2,
                modes: Array(0...13),
                modePrice: modePrice
            )
        }
        let chosen = Set(modes.map { (mode: UInt32) -> UInt32 in (mode >> 8) & 0xF })
        #expect(chosen.isSuperset(of: [1, 2]))
        modes.withElementSpan { modes in
            pixels.withMutableElementSpan { span in
                InverseTransforms.addPredictions(
                    to: &span,
                    width: 70,
                    height: 45,
                    blockBits: 2,
                    blockColumns: ForwardTransforms.subsampled(70, bits: 2),
                    modes: modes
                )
            }
        }
        #expect(pixels == original)
    }

    @Test("The color transform is reversed by the decoder", arguments: [2, 4, 6])
    func colorTransform(blockBits: Int) {
        for (width, height) in Self.sizes {
            let original = Self.smoothPixels(width: width, height: height, seed: 3)
            var pixels = original
            let elements = pixels.withMutableElementSpan { span in
                ForwardTransforms.applyColorTransform(to: &span, width: width, height: height, blockBits: blockBits)
            }
            elements.withElementSpan { elements in
                pixels.withMutableElementSpan { span in
                    InverseTransforms.addColorDeltas(
                        to: &span,
                        width: width,
                        height: height,
                        blockBits: blockBits,
                        blockColumns: ForwardTransforms.subsampled(width, bits: blockBits),
                        elements: elements
                    )
                }
            }
            #expect(pixels == original, "\(width)×\(height)")
        }
    }

    @Test("The color transform finds the channels' dependence on green")
    func colorTransformFit() {
        var pixels = Self.smoothPixels(width: 64, height: 64, seed: 4)
        let elements = pixels.withMutableElementSpan { span in
            ForwardTransforms.applyColorTransform(to: &span, width: 64, height: 64, blockBits: 4)
        }
        #expect(elements.contains { $0 & 0xFF_FFFF != 0 })
    }

    @Test("Subtracting green is reversed by the decoder")
    func subtractGreen() {
        let original = Self.smoothPixels(width: 37, height: 5, seed: 8)
        var pixels = original
        pixels.withMutableElementSpan { span in
            ForwardTransforms.subtractGreen(&span)
            InverseTransforms.addGreen(to: &span, count: span.count)
        }
        #expect(pixels == original)
    }

    @Test("Color indexes are expanded by the decoder", arguments: [1, 2, 3, 4, 5, 16, 17, 256])
    func colorIndexing(colorCount: Int) throws {
        for (width, height) in Self.sizes {
            var generator = SplitMix64(state: UInt64(colorCount))
            let colors = (0..<colorCount).map { UInt32($0) &* 0x0103_0507 ^ 0x8040_2010 }
            let original = (0..<width * height).map { _ in colors[generator.next(below: colorCount)] }
            var pixels = original

            let palette = try #require(original.withElementSpan { Palette($0) })
            #expect(palette.colors == palette.colors.sorted())
            let packedWidth = pixels.withMutableElementSpan { span in
                palette.applyIndexing(to: &span, width: width, height: height)
            }
            #expect(packedWidth == ForwardTransforms.subsampled(width, bits: palette.widthBits))

            var table = [UInt32](repeating: 0, count: 256)
            var color: UInt32 = 0
            for (index, delta) in palette.deltas.enumerated() {
                color = InverseTransforms.add(color, delta)
                table[index] = color
            }
            table.withElementSpan { table in
                pixels.withMutableElementSpan { span in
                    InverseTransforms.expandColorIndexes(
                        in: &span,
                        width: width,
                        packedWidth: packedWidth,
                        height: height,
                        widthBits: palette.widthBits,
                        colors: table
                    )
                }
            }
            #expect(pixels == original, "\(colorCount) colors, \(width)×\(height)")
        }
    }

    @Test("An image with more than 256 colors has no palette")
    func tooManyColors() {
        let pixels = (0..<257).map { UInt32($0) }
        #expect(pixels.withElementSpan { Palette($0) } == nil)
        #expect(pixels.dropLast().withElementSpan { Palette($0) }?.colors.count == 256)
    }

    @Test("The analysis picks a palette for few colors and prediction for smooth images")
    func analysis() {
        let twoColors = (0..<400).map { $0 % 3 == 0 ? UInt32(0xFF00_0000) : 0xFFFF_FFFF }
        let paletteChoice = twoColors.withElementSpan { Analysis.chooseTransforms($0, width: 20, height: 20).choice }
        guard case .palette = paletteChoice else {
            Issue.record("Expected a palette, got \(paletteChoice)")
            return
        }

        let smooth = Self.smoothPixels(width: 64, height: 64, seed: 9)
        let smoothChoice = smooth.withElementSpan { Analysis.chooseTransforms($0, width: 64, height: 64).choice }
        guard case .spatial(_, true) = smoothChoice else {
            Issue.record("Expected prediction, got \(smoothChoice)")
            return
        }
    }
}

extension Array where Element == UInt32 {
    fileprivate func withElementSpan<Result>(_ body: (Span<UInt32>) -> Result) -> Result {
        withUnsafeBufferPointer { unsafe body($0.span) }
    }

    fileprivate mutating func withMutableElementSpan<Result>(_ body: (inout MutableSpan<UInt32>) -> Result) -> Result {
        withUnsafeMutableBufferPointer { buffer in
            var span = unsafe buffer.mutableSpan
            return body(&span)
        }
    }
}

extension ArraySlice where Element == UInt32 {
    fileprivate func withElementSpan<Result>(_ body: (Span<UInt32>) -> Result) -> Result {
        withUnsafeBufferPointer { unsafe body($0.span) }
    }
}
