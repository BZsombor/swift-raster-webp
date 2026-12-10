import RasterWebPCore
import Testing

@testable import RasterWebPEncoder

@Suite("The encoder's copy of the input pixels")
struct ARGBImageTests {
    private func image(
        _ bytes: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat
    ) throws(WebPError) -> (pixels: [UInt32], hasAlpha: Bool) {
        try bytes.withUnsafeBufferPointer { (buffer) throws(WebPError) in
            let image = try ARGBImage(
                buffer.span,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                format: format
            )
            return (image.pixels, image.hasAlpha)
        }
    }

    @Test("Four-byte formats keep every channel")
    func fourByteFormats() throws {
        let rgba: [UInt8] = [0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0xFF]
        let fromRGBA = try image(rgba, width: 2, height: 1, bytesPerRow: 8, format: .rgba8)
        #expect(fromRGBA.pixels == [0x4010_2030, 0xFF50_6070])
        #expect(fromRGBA.hasAlpha)

        let bgra: [UInt8] = [0x30, 0x20, 0x10, 0x40, 0x70, 0x60, 0x50, 0xFF]
        let fromBGRA = try image(bgra, width: 2, height: 1, bytesPerRow: 8, format: .bgra8)
        #expect(fromBGRA.pixels == fromRGBA.pixels)
    }

    @Test("Three-byte formats become opaque")
    func threeByteFormats() throws {
        let rgb = try image([1, 2, 3, 4, 5, 6], width: 2, height: 1, bytesPerRow: 6, format: .rgb8)
        #expect(rgb.pixels == [0xFF01_0203, 0xFF04_0506])
        #expect(!rgb.hasAlpha)

        let bgr = try image([3, 2, 1, 6, 5, 4], width: 2, height: 1, bytesPerRow: 6, format: .bgr8)
        #expect(bgr.pixels == rgb.pixels)
    }

    @Test("Opaque four-byte pixels have no alpha")
    func opaqueImage() throws {
        let result = try image([1, 2, 3, 255, 4, 5, 6, 255], width: 1, height: 2, bytesPerRow: 4, format: .rgba8)
        #expect(!result.hasAlpha)
    }

    @Test("Padding at the end of each row is skipped")
    func rowPadding() throws {
        // Two rows of one RGB pixel, each followed by two bytes of padding. The last row needs
        // no padding.
        let bytes: [UInt8] = [1, 2, 3, 0xEE, 0xEE, 4, 5, 6]
        let result = try image(bytes, width: 1, height: 2, bytesPerRow: 5, format: .rgb8)
        #expect(result.pixels == [0xFF01_0203, 0xFF04_0506])
    }

    @Test(
        "Invalid sizes and layouts are rejected",
        arguments: [
            (width: 0, height: 1, bytesPerRow: 4, count: 4, detail: WebPError.Detail.invalidImageSize),
            (width: 1, height: 0, bytesPerRow: 4, count: 4, detail: .invalidImageSize),
            (width: 16384, height: 1, bytesPerRow: 65536, count: 65536, detail: .invalidImageSize),
            (width: 1, height: 16384, bytesPerRow: 4, count: 65536, detail: .invalidImageSize),
            (width: 2, height: 1, bytesPerRow: 7, count: 8, detail: .invalidInputBytesPerRow),
            (width: 2, height: 2, bytesPerRow: 8, count: 15, detail: .pixelBufferTooSmall),
            (width: 1, height: 3, bytesPerRow: Int.max / 2, count: 8, detail: .pixelBufferTooSmall),
        ]
    )
    func invalidInput(
        _ input: (width: Int, height: Int, bytesPerRow: Int, count: Int, detail: WebPError.Detail)
    ) {
        let bytes = [UInt8](repeating: 0, count: input.count)
        #expect(throws: WebPError(input.detail)) {
            try image(bytes, width: input.width, height: input.height, bytesPerRow: input.bytesPerRow, format: .rgba8)
        }
    }

    @Test("The largest allowed size is accepted")
    func largestSize() throws {
        let bytes = [UInt8](repeating: 7, count: 16383 * 3)
        let result = try image(bytes, width: 16383, height: 1, bytesPerRow: 16383 * 3, format: .rgb8)
        #expect(result.pixels.count == 16383)
        #expect(result.pixels.allSatisfy { $0 == 0xFF07_0707 })
    }
}
