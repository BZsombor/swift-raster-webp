import RasterWebP
import Testing

@Suite("Edge cases")
struct EdgeCaseTests {
    static let efforts: [WebPEncodingEffort] = [.fast, .balanced, .best]

    static func roundTrip(_ pixels: [UInt8], width: Int, height: Int, effort: WebPEncodingEffort) throws {
        let file = try WebPEncoder.encodeLossless(
            pixels,
            width: width,
            height: height,
            options: WebPLosslessEncodingOptions(effort: effort)
        )
        let decoded = try WebPDecoder.decode(file)
        #expect(decoded.width == width && decoded.height == height)
        #expect(decoded.pixels == pixels)
    }

    @Test("The longest rows and columns round-trip", arguments: efforts)
    func extremeSizes(effort: WebPEncodingEffort) throws {
        let line = TestImage.gradient(width: 16383, height: 1)
        try Self.roundTrip(line, width: 16383, height: 1, effort: effort)
        try Self.roundTrip(line, width: 1, height: 16383, effort: effort)
        let noise = TestImage.noise(width: 16383, height: 1, seed: 20)
        try Self.roundTrip(noise, width: 1, height: 16383, effort: effort)
    }

    /// Every count up to 17, around the 2-, 4- and 16-color packing limits, and around the
    /// 256-color palette limit.
    static let colorCounts = Array(1...17) + [31, 32, 33, 127, 128, 129, 255, 256, 257]

    @Test("Images of 1 to 257 colors round-trip", arguments: efforts)
    func colorCounts(effort: WebPEncodingEffort) throws {
        var generator = SplitMix64(state: 21)
        let palette = (0..<257).map { _ in [generator.byte(), generator.byte(), generator.byte(), generator.byte()] }
        for count in Self.colorCounts {
            // Every color appears, in an order that is neither sorted nor periodic.
            let pixels = (0..<400).flatMap { index in palette[(index * 7 + index / 13) % count] }
            try Self.roundTrip(pixels, width: 20, height: 20, effort: effort)
        }
    }

    @Test("Fully transparent images round-trip with and without their colors", arguments: efforts)
    func transparent(effort: WebPEncodingEffort) throws {
        var generator = SplitMix64(state: 22)
        var colored: [UInt8] = []
        for _ in 0..<30 * 20 {
            colored += [generator.byte(), generator.byte(), generator.byte(), 0]
        }
        try Self.roundTrip(colored, width: 30, height: 20, effort: effort)
        try Self.roundTrip([UInt8](repeating: 0, count: 30 * 20 * 4), width: 30, height: 20, effort: effort)

        let options = WebPLosslessEncodingOptions(effort: effort, preservesTransparentColor: false)
        let file = try WebPEncoder.encodeLossless(colored, width: 30, height: 20, options: options)
        #expect(try WebPDecoder.decode(file).pixels == [UInt8](repeating: 0, count: 30 * 20 * 4))
    }
}
