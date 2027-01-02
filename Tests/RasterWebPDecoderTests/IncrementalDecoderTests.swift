import RasterWebP
import Testing

/// Still images and animations whose files are small enough to cut at every byte.
private let files: [(name: String, bytes: [UInt8])] =
    Fixtures.all + [
        ("anim_background", PackageResources.anim_background_webp),
        ("anim_edges", PackageResources.anim_edges_webp),
        ("anim_lossy_alpha", PackageResources.anim_lossy_alpha_webp),
        ("anim_metadata", PackageResources.anim_metadata_webp),
    ]

/// Checks that the finished rows of an image equal those of the complete one, and that the others
/// are empty.
private func expectRows(_ count: Int, of image: WebPImage?, match complete: WebPImage, _ comment: Comment) {
    guard count > 0 else {
        #expect(image == nil, comment)
        return
    }
    guard let image else {
        Issue.record("No image for \(count) rows of \(comment)")
        return
    }
    let end = count * complete.bytesPerRow
    #expect(image.width == complete.width && image.height == complete.height, comment)
    #expect(image.pixels.count == complete.pixels.count, comment)
    #expect(image.pixels[..<end] == complete.pixels[..<end], comment)
    #expect(image.pixels[end...].allSatisfy { $0 == 0 }, comment)
}

/// The image, or the error, of decoding a file in parts.
private func decode(
    _ bytes: [UInt8],
    cuts: [Int],
    options: WebPDecodingOptions = WebPDecodingOptions()
) -> Result<WebPImage, WebPError> {
    var decoder = WebPIncrementalDecoder(options: options)
    do throws(WebPError) {
        for cut in cuts {
            try decoder.update(Array(bytes[..<cut]))
        }
        try decoder.update(bytes)
    } catch {
        return .failure(error)
    }
    guard let image = decoder.image(), decoder.decodedRowCount == image.height else {
        return .failure(WebPError(.truncated))
    }
    return .success(image)
}

@Suite("Incremental decoding")
struct IncrementalDecoderTests {
    @Test(arguments: files)
    func everyPrefixShowsFinishedRows(name: String, bytes: [UInt8]) throws {
        let complete = try WebPDecoder.decode(bytes)
        var decoder = WebPIncrementalDecoder()
        var rowCount = 0
        for end in 0...bytes.count {
            try decoder.update(Array(bytes[..<end]))
            #expect(decoder.decodedRowCount >= rowCount)
            if decoder.decodedRowCount != rowCount || end == 0 {
                rowCount = decoder.decodedRowCount
                expectRows(rowCount, of: decoder.image(), match: complete, "\(name) at \(end)")
            }
        }
        #expect(rowCount == complete.height)
        #expect(decoder.info == (try WebPImageInfo(parsing: bytes)))
    }

    // Unlike above, every file arrives in only two parts, so each cut is the first one. Every cut
    // decodes the file again, so there are only about 50, which also differ between the files.
    @Test(arguments: files)
    func cutsContinue(name: String, bytes: [UInt8]) throws {
        let complete = try WebPDecoder.decode(bytes)
        for end in stride(from: bytes.count % 7, to: bytes.count, by: max(bytes.count / 50, 1)) {
            var decoder = WebPIncrementalDecoder()
            try decoder.update(Array(bytes[..<end]))
            expectRows(decoder.decodedRowCount, of: decoder.image(), match: complete, "\(name) at \(end)")
            try decoder.update(bytes)
            #expect(decoder.image() == complete, "\(name) continued at \(end)")
        }
    }

    // Encoders list the predictor transform first, so its output is final. Here another transform
    // changes the rows after it, and the next rows must still be predicted from its own output.
    @Test(arguments: [false, true])
    func transformsAfterThePredictor(usesPalette: Bool) throws {
        var generator = SplitMix64(state: 0x9E37)
        let (width, height) = (37, 29)
        let bytes = VP8LFile.make(width: width, height: height) { writer in
            writer.write(1, bits: 1)
            if usesPalette {
                // Four colors, whose indexes are packed into one pixel for every four.
                writer.write(3, bits: 2)
                writer.write(3, bits: 8)
                writer.write(0, bits: 1)
                writer.writeSingleSymbolCode(50)
                writer.writeConstantCodes(red: 7, blue: 90, alpha: 60)
            } else {
                // The subtract green transform.
                writer.write(2, bits: 2)
            }

            // Blocks of 4x4 pixels that are all predicted from the pixel above.
            writer.write(1, bits: 1)
            writer.write(0, bits: 2)
            writer.write(0, bits: 3)
            writer.write(0, bits: 1)
            writer.writeSingleSymbolCode(2)
            writer.writeConstantCodes()

            writer.writePlainImageHeader()
            for alphabetSize in [280, 256, 256] {
                writer.writeUniformCode(symbols: Set(0..<256), length: 8, alphabetSize: alphabetSize)
            }
            writer.writeSingleSymbolCode(0)
            writer.writeSingleSymbolCode(0)
            for _ in 0..<(width * height) {
                writer.write(generator.pixel(), bits: 24)
            }
        }

        let complete = try WebPDecoder.decode(bytes)
        #expect(Set(complete.pixels).count > 4)
        var decoder = WebPIncrementalDecoder()
        for end in 0...bytes.count {
            let rowCount = decoder.decodedRowCount
            try decoder.update(Array(bytes[..<end]))
            if decoder.decodedRowCount != rowCount {
                expectRows(decoder.decodedRowCount, of: decoder.image(), match: complete, "at \(end)")
            }
        }
        #expect(decoder.image() == complete)
    }

    @Test func largerStillImagesAppearBeforeTheirEnd() throws {
        for (name, bytes) in [("mixed", PackageResources.mixed_webp), ("noise", PackageResources.noise_webp)] {
            var decoder = WebPIncrementalDecoder()
            try decoder.update(Array(bytes[..<(bytes.count * 3 / 4)]))
            let height = try #require(decoder.info).height
            #expect(decoder.decodedRowCount > height / 2, "\(name)")
            #expect(decoder.decodedRowCount < height, "\(name)")
        }
    }

    @Test(arguments: [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8], [WebPAlphaMode.straight, .premultiplied])
    func outputFormats(format: WebPPixelFormat, alphaMode: WebPAlphaMode) throws {
        let options = WebPDecodingOptions(pixelFormat: format, alphaMode: alphaMode)
        for (name, bytes) in [
            ("lossy_alpha_raw", PackageResources.lossy_alpha_raw_webp),
            ("mixed", PackageResources.mixed_webp),
            ("anim_lossy_alpha", PackageResources.anim_lossy_alpha_webp),
        ] {
            let complete = try WebPDecoder.decode(bytes, options: options)
            var decoder = WebPIncrementalDecoder(options: options)
            try decoder.update(Array(bytes[..<(bytes.count - 60)]))
            #expect(decoder.decodedRowCount > 0, "\(name)")
            expectRows(decoder.decodedRowCount, of: decoder.image(), match: complete, "\(name)")
            try decoder.update(bytes)
            #expect(decoder.image() == complete, "\(name)")
        }
    }

    @Test func damagedFilesFailLikeACompleteDecode() {
        var generator = SplitMix64(state: 0x1A7E)
        var failureCount = 0
        for (name, original) in files where original.count < 6000 {
            for _ in 0..<40 {
                var bytes = original
                for _ in 0...generator.next(below: 3) {
                    bytes[generator.next(below: bytes.count)] = UInt8(truncatingIfNeeded: generator.next())
                }
                // Damaged dimensions must not make the test slow.
                var options = WebPDecodingOptions()
                options.limits.maximumPixelCount = 1 << 20

                let expected = Result { () throws(WebPError) in try WebPDecoder.decode(bytes, options: options) }
                // While the header promises more bytes, the file counts as still arriving.
                let declaredCount = (0..<4).reduce(8) { $0 + Int(bytes[4 + $1]) << (8 * $1) }
                let isComplete = declaredCount <= bytes.count
                let cuts = (0..<generator.next(below: 6)).map { _ in generator.next(below: bytes.count) }.sorted()
                let actual = decode(bytes, cuts: cuts, options: options)
                switch (expected, actual) {
                case _ where !isComplete:
                    break
                case (.success(let expected), .success(let actual)):
                    #expect(expected == actual, "\(name) with cuts \(cuts)")
                case (.failure(let expected), .failure(let actual)):
                    failureCount += 1
                    #expect(expected.kind == actual.kind, "\(name) with cuts \(cuts)")
                default:
                    Issue.record("\(name) with cuts \(cuts): \(expected) is not \(actual)")
                }
            }
        }
        #expect(failureCount > 100)
    }

    @Test func errorsAreRepeatedAndKeepTheRows() throws {
        // The second frame is damaged, which the decoder notices after showing the first one.
        var bytes = PackageResources.anim_edges_webp
        let header = Array("ANMF".utf8)
        let frames = bytes.indices.dropLast(4).filter { Array(bytes[$0..<($0 + 4)]) == header }
        let second = try #require(frames.dropFirst().first)
        bytes[second + 8 + 2] = 0xFF

        var decoder = WebPIncrementalDecoder()
        try decoder.update(Array(bytes[..<second]))
        let image = try #require(decoder.image())
        for _ in 0..<2 {
            let error = #expect(throws: WebPError.self) { try decoder.update(bytes) }
            #expect(error?.kind == .malformedContainer)
            #expect(decoder.image() == image)
        }
    }

    @Test func fewerBytesThanBeforeAreRejected() throws {
        let bytes = PackageResources.noise_webp
        var decoder = WebPIncrementalDecoder()
        try decoder.update(Array(bytes[..<5000]))
        let error = #expect(throws: WebPError.self) { try decoder.update(Array(bytes[..<4999])) }
        #expect(error?.kind == .truncated)

        // The mistake does not end the decoding.
        try decoder.update(bytes)
        #expect(decoder.image() == (try WebPDecoder.decode(bytes)))
    }

    @Test func dataThatIsNoWebPFileFailsAtItsFirstByte() throws {
        var decoder = WebPIncrementalDecoder()
        try decoder.update([])
        #expect(decoder.info == nil)
        let error = #expect(throws: WebPError.self) { try decoder.update(Array("GIF89a".utf8)) }
        #expect(error?.kind == .notWebP)
    }

    @Test func anAnimationThatEndsWithoutFramesFails() throws {
        // The animation flag of a file that contains a still image.
        var bytes = PackageResources.extended_webp
        bytes[20] |= 0x02
        var decoder = WebPIncrementalDecoder()
        try decoder.update(Array(bytes[..<30]))
        let error = #expect(throws: WebPError.self) { try decoder.update(bytes) }
        #expect(error?.kind == .malformedContainer)
    }

    @Test func bytesAfterTheFileAreIgnored() throws {
        for (name, bytes) in files where bytes.count < 3000 {
            let actual = decode(bytes + [UInt8](repeating: 0x55, count: 100), cuts: [bytes.count / 2, bytes.count + 1])
            #expect(try actual.get() == WebPDecoder.decode(bytes), "\(name)")
        }
    }

    @Test func copiesContinueIndependently() throws {
        for bytes in [PackageResources.noise_webp, PackageResources.lossy_q95_sharpness_webp] {
            let complete = try WebPDecoder.decode(bytes)
            var first = WebPIncrementalDecoder()
            try first.update(Array(bytes[..<(bytes.count * 3 / 4)]))
            var second = first
            let partial = try #require(first.image())
            try first.update(bytes)
            #expect(second.image() == partial)
            try second.update(bytes)
            #expect(first.image() == complete && second.image() == complete)
        }
    }

    @Test func limitsIncludeTheReturnedImage() throws {
        // The decoder's pixels and the returned image, and for a lossless image the
        // untransformed pixels, take 4 bytes per pixel each.
        for (bytes, copies) in [(PackageResources.noise_webp, 3), (PackageResources.lossy_q75_webp, 2)] {
            let info = try WebPImageInfo(parsing: bytes)
            let pixelBytes = info.width * info.height * 4
            var options = WebPDecodingOptions()

            options.limits.maximumMemoryByteCount = copies * pixelBytes
            var decoder = WebPIncrementalDecoder(options: options)
            let error = #expect(throws: WebPError.self) { try decoder.update(bytes) }
            #expect(error?.kind == .limitExceeded)

            options.limits.maximumMemoryByteCount = copies * pixelBytes + 400_000
            #expect(try decode(bytes, cuts: [bytes.count / 2], options: options).get() == WebPDecoder.decode(bytes))

            options.limits.maximumPixelCount = info.width * info.height - 1
            decoder = WebPIncrementalDecoder(options: options)
            let pixelError = #expect(throws: WebPError.self) { try decoder.update(Array(bytes[..<40])) }
            #expect(pixelError?.kind == .limitExceeded)
        }
    }

    @Test func aHugeCanvasNeedsNoMemoryBeforeItsPixels() throws {
        // Only the header of a large VP8L image, in a file that claims to be longer. The largest
        // size would exceed every memory limit on a 32-bit platform.
        var bytes = VP8LFile.make(width: 8192, height: 8192) { writer in
            for _ in 0..<1000 {
                writer.write(0, bits: 32)
            }
        }
        bytes = Array(bytes[..<25])
        var decoder = WebPIncrementalDecoder(
            options: WebPDecodingOptions(
                limits: WebPDecodingLimits(maximumPixelCount: .max, maximumMemoryByteCount: .max)
            )
        )
        try decoder.update(bytes)
        #expect(decoder.info?.width == 8192)
        #expect(decoder.image() == nil)
    }
}
