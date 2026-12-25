import RasterWebP
import Testing

@Suite("Images created by callers")
struct WebPImageTests {
    @Test("A changed image encodes and decodes to its pixels")
    func changedImage() throws {
        let pixels = TestImage.gradient(width: 20, height: 10)
        let decoded = try WebPDecoder.decode(try WebPEncoder.encodeLossless(pixels, width: 20, height: 10))

        var changed = decoded.pixels
        changed[0] ^= 0xFF
        let image = try WebPImage(pixels: changed, width: decoded.width, height: decoded.height)
        #expect(image.bytesPerRow == 80 && image.pixelFormat == .rgba8 && image.alphaMode == .straight)
        #expect(try WebPDecoder.decode(try WebPEncoder.encodeLossless(image)) == image)
    }

    @Test("Padded rows encode like packed ones")
    func paddedRows() throws {
        let packed: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        // The last row needs no padding.
        let padded: [UInt8] = [1, 2, 3, 4, 5, 6, 0, 0, 7, 8, 9, 10, 11, 12]
        let image = try WebPImage(pixels: padded, width: 2, height: 2, bytesPerRow: 8, pixelFormat: .rgb8)
        #expect(
            try WebPEncoder.encodeLossless(image)
                == WebPEncoder.encodeLossless(packed, width: 2, height: 2, pixelFormat: .rgb8)
        )
    }

    @Test(
        "A size or layout that does not fit is rejected",
        arguments: [
            (0, 1, nil), (1, 0, nil), (-1, 1, nil), (1, -1, nil), (Int.min, 1, nil), (Int.max, 1, nil),
            (1, Int.max, nil), (Int.max / 2, Int.max / 2, nil), (3, 2, nil), (2, 3, nil),
            (2, 2, 7), (2, 2, 9), (2, 2, 0), (2, 2, -8), (2, 2, Int.max), (1, 1, Int.min),
        ] as [(Int, Int, Int?)]
    )
    func invalidLayout(width: Int, height: Int, bytesPerRow: Int?) {
        let error = #expect(throws: WebPError.self) {
            try WebPImage(
                pixels: [UInt8](repeating: 0, count: 16),
                width: width,
                height: height,
                bytesPerRow: bytesPerRow
            )
        }
        #expect(error?.kind == .invalidImage)
    }
}
