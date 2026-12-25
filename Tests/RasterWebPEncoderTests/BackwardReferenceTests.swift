import RasterWebP
import RasterWebPCore
import Testing

@testable import RasterWebPEncoder

@Suite("Backward references")
struct BackwardReferenceTests {
    /// Reads a value back from its prefix symbol and extra bits, as RFC 9649, section 3.6.2.1
    /// describes.
    private func value(symbol: Int, extraBits: UInt32) -> Int {
        guard symbol >= 4 else { return symbol + 1 }
        let extraBitCount = (symbol - 2) >> 1
        let offset = (2 + (symbol & 1)) << extraBitCount
        return offset + Int(extraBits) + 1
    }

    @Test("Prefix symbols and extra bits give back every value")
    func prefixCodes() {
        var values = Array(1...5000)
        values += stride(from: 5001, through: 1 << 20, by: 997)
        values += [4096, 4097, (1 << 20) - 1, 1 << 20]
        for value in values {
            let code = CopyCodes.prefix(value)
            #expect(code.extraBits < 1 << code.extraBitCount)
            #expect(self.value(symbol: code.symbol, extraBits: code.extraBits) == value)
        }
        #expect(CopyCodes.prefix(4096).symbol < 24)
        #expect(CopyCodes.prefix(1 << 20).symbol < 40)
    }

    @Test("Short distance codes stand for their distance", arguments: [1, 2, 3, 7, 8, 9, 100, 16383])
    func shortDistanceCodes(width: Int) {
        let offsets = LosslessTables.distanceOffsets
        let codes = CopyCodes.shortDistanceCodes(width: width)
        for distance in 1..<codes.count where codes[distance] != 0 {
            let code = Int(codes[distance])
            let x = Int(offsets[(code - 1) * 2])
            let y = Int(offsets[(code - 1) * 2 + 1])
            #expect(max(x + y * width, 1) == distance)
        }
        // The pixel to the left and the one above have short codes.
        #expect(codes[1] != 0)
        #expect(codes[width] != 0)
        let encoded = codes.withUnsafeBufferPointer { buffer in
            unsafe CopyCodes.distanceCode(1000 * width, shortCodes: buffer.span)
        }
        #expect(encoded == 1000 * width + 120)
    }

    @Test("Copies reach as far as distance codes can, and no farther", arguments: [1023, 1030])
    func farCopies(period: Int) throws {
        // Every row of noise repeats the row `period` rows above it. With 1024-pixel rows, a
        // period of 1023 rows is within reach of a copy and 1030 is not. The image is larger
        // than the ring of hash chain links, so the links wrap around.
        let width = 1024
        let height = 1100
        var generator = SplitMix64(state: 11)
        let rows = (0..<period).map { _ in (0..<width * 4).map { _ in generator.byte() } }
        let pixels = (0..<height).flatMap { rows[$0 % period] }

        var options = WebPLosslessEncodingOptions()
        options.effort = .fast
        let file = try WebPEncoder.encodeLossless(pixels, width: width, height: height, options: options)
        #expect(try WebPDecoder.decode(file).pixels == pixels)

        // The parse of the pixels themselves copies whole rows only when they are within reach.
        // The chains are followed to their full depth: after rows of noise, the adaptive
        // depth would follow them only one link, which tests the heuristic, not the reach.
        let values = (0..<width * height).map { index in
            pixels[index * 4..<index * 4 + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        let parse = values.withUnsafeBufferPointer { buffer in
            unsafe MatchFinder.parse(
                buffer.span,
                width: width,
                settings: .init(chainDepth: 8, shallowChainDepth: 8, lazy: false, minimumLength: 4)
            )
        }
        var copied = 0
        parse.forEach(pixelCount: values.count) { _ in
        } copy: { _, length, distance in
            #expect(distance <= Parse.maximumDistance)
            copied += length
        }
        if period == 1023 {
            #expect(copied >= (height - period) * width)
        } else {
            #expect(copied < width)
        }
    }
}
