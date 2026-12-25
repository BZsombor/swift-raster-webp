import RasterWebP
import Testing

@Suite("Lossless round trips")
struct RoundTripTests {
    static let efforts: [WebPEncodingEffort] = [.fast, .balanced, .best]

    static let images: [(name: String, width: Int, height: Int, pixels: [UInt8])] = [
        ("1×1", 1, 1, [1, 2, 3, 4]),
        ("1×9", 1, 9, TestImage.gradient(width: 1, height: 9)),
        ("9×1", 9, 1, TestImage.gradient(width: 9, height: 1)),
        ("gradient", 67, 45, TestImage.gradient(width: 67, height: 45)),
        ("noise", 33, 17, TestImage.noise(width: 33, height: 17, seed: 1)),
        ("two colors", 40, 30, TestImage.palette(width: 40, height: 30, colorCount: 2, seed: 2)),
        ("17 colors", 40, 30, TestImage.palette(width: 40, height: 30, colorCount: 17, seed: 3)),
        ("300 colors", 50, 50, TestImage.palette(width: 50, height: 50, colorCount: 300, seed: 4)),
        ("solid", 64, 64, TestImage.solid(width: 64, height: 64)),
        ("smooth", 97, 81, TestImage.smooth(width: 97, height: 81, seed: 5)),
        ("three colors", 41, 9, TestImage.palette(width: 41, height: 9, colorCount: 3, seed: 6)),
        ("five colors", 43, 7, TestImage.palette(width: 43, height: 7, colorCount: 5, seed: 7)),
        ("16 colors", 45, 11, TestImage.palette(width: 45, height: 11, colorCount: 16, seed: 8)),
        ("256 colors", 70, 70, TestImage.palette(width: 70, height: 70, colorCount: 256, seed: 9)),
        ("long runs", 150, 100, TestImage.solid(width: 150, height: 100)),
        ("tiles", 83, 61, TestImage.tiles(width: 83, height: 61, seed: 10)),
        ("regions", 90, 70, TestImage.regions(width: 90, height: 70, seed: 11)),
    ]

    @Test("Every image decodes to its pixels", arguments: images.indices, efforts.indices)
    func roundTrip(image index: Int, effort: Int) throws {
        let image = Self.images[index]
        var options = WebPLosslessEncodingOptions()
        options.effort = Self.efforts[effort]
        let file = try WebPEncoder.encodeLossless(
            image.pixels,
            width: image.width,
            height: image.height,
            options: options
        )

        let info = try WebPImageInfo(parsing: file)
        #expect(info.compression == .lossless)
        #expect(info.width == image.width && info.height == image.height)
        let decoded = try WebPDecoder.decode(file)
        #expect(decoded.pixels == image.pixels, "\(image.name)")
    }

    @Test("Opaque images do not set the alpha hint")
    func opaqueHint() throws {
        let pixels = TestImage.solid(width: 8, height: 8)
        let file = try WebPEncoder.encodeLossless(pixels, width: 8, height: 8)
        #expect(try !WebPImageInfo(parsing: file).hasAlpha)
        let transparent = try WebPEncoder.encodeLossless(TestImage.gradient(width: 8, height: 8), width: 8, height: 8)
        #expect(try WebPImageInfo(parsing: transparent).hasAlpha)
    }

    @Test(
        "Every input format and padded rows give the same file",
        arguments: [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8],
        efforts.indices
    )
    func formats(_ format: WebPPixelFormat, effort: Int) throws {
        var options = WebPLosslessEncodingOptions()
        options.effort = Self.efforts[effort]
        let width = 13
        let height = 7
        var rgba = TestImage.noise(width: width, height: height, seed: 9)
        if format.bytesPerPixel == 3 {
            for alpha in stride(from: 3, to: rgba.count, by: 4) { rgba[alpha] = 255 }
        }
        // Each row is followed by five bytes that are not part of the image.
        var padded: [UInt8] = []
        for row in 0..<height {
            for column in 0..<width {
                let start = (row * width + column) * 4
                let (red, green, blue, alpha) = (rgba[start], rgba[start + 1], rgba[start + 2], rgba[start + 3])
                switch format {
                case .rgba8: padded += [red, green, blue, alpha]
                case .bgra8: padded += [blue, green, red, alpha]
                case .rgb8: padded += [red, green, blue]
                default: padded += [blue, green, red]
                }
            }
            padded += [7, 7, 7, 7, 7]
        }
        let expected = try WebPEncoder.encodeLossless(rgba, width: width, height: height, options: options)
        let file = try padded.withUnsafeBufferPointer { buffer in
            try unsafe WebPEncoder.encodeLossless(
                buffer.span,
                width: width,
                height: height,
                bytesPerRow: width * format.bytesPerPixel + 5,
                pixelFormat: format,
                options: options
            )
        }
        #expect(file == expected)
        #expect(try WebPDecoder.decode(file).pixels == rgba)
    }

    @Test("A decoded image encodes to the same pixels")
    func decodedImage() throws {
        let pixels = TestImage.gradient(width: 20, height: 10)
        let image = try WebPDecoder.decode(try WebPEncoder.encodeLossless(pixels, width: 20, height: 10))
        let again = try WebPDecoder.decode(try WebPEncoder.encodeLossless(image))
        #expect(again.pixels == pixels)

        var options = WebPDecodingOptions()
        options.alphaMode = .premultiplied
        let premultiplied = try WebPDecoder.decode(try WebPEncoder.encodeLossless(image), options: options)
        #expect(throws: WebPError.self) { try WebPEncoder.encodeLossless(premultiplied) }
    }
}
