import RasterWebP
import Testing

/// The code of the documentation that needs only the standard library.
///
/// `SnippetTests` checks that every snippet in the documentation appears here or in the other
/// files of this target, so the snippets compile and run.
@Suite("Decoding snippets")
struct DecodingSnippets {
    private let bytes = file

    @Test func decode() throws {
        let image = try WebPDecoder.decode(bytes)

        print(image.width, image.height)
        print(image.pixels.count)  // RGBA, four bytes per pixel
        #expect(image.pixels.count == image.width * image.height * 4)
    }

    @Test func outputFormat() throws {
        let options = WebPDecodingOptions(pixelFormat: .bgra8, alphaMode: .premultiplied)
        let image = try WebPDecoder.decode(bytes, options: options)
        #expect(image.pixelFormat == .bgra8 && image.alphaMode == .premultiplied)
    }

    @Test func oneFormatOption() throws {
        let options = WebPDecodingOptions(pixelFormat: .bgra8)
        let image = try WebPDecoder.decode(bytes, options: options)
        #expect(image.pixelFormat == .bgra8 && image.alphaMode == .straight)
    }

    @Test func changedOptions() throws {
        var options = WebPDecodingOptions()
        options.pixelFormat = .bgra8
        options.alphaMode = .premultiplied
        options.limits.maximumPixelCount = 50_000_000

        let image = try WebPDecoder.decode(bytes, options: options)
        #expect(image.pixelFormat == .bgra8 && image.alphaMode == .premultiplied)
    }

    @Test func limits() throws {
        let limits = WebPDecodingLimits(
            maximumPixelCount: 16_000_000,
            maximumMemoryByteCount: 256 << 20,
            maximumFrameCount: 1_000,
            maximumAnimationPixelCount: 500_000_000
        )
        let image = try WebPDecoder.decode(bytes, options: WebPDecodingOptions(limits: limits))
        #expect(image.width > 0)
    }

    @Test func rejectEarly() {
        #expect(throws: UploadRejected.self) {
            let info = try WebPImageInfo(parsing: bytes)
            guard !info.isAnimated, info.width <= 4096, info.height <= 4096 else {
                throw UploadRejected()
            }
        }
    }

    @Test func handleErrors() {
        let options = WebPDecodingOptions()
        do {
            let image = try WebPDecoder.decode(bytes, options: options)
            store(image)
        } catch {
            switch error.kind {
            case .limitExceeded:
                reject("The image is too large.")
            case .notWebP:
                reject("The file is not a WebP image.")
            default:
                reject("The image is damaged: \(error)")
            }
        }
    }

    @Test func properties() throws {
        let info = try WebPImageInfo(parsing: bytes)

        print(info.width, info.height)
        print(info.compression)
        print(info.hasAlpha)
        #expect(info.isAnimated)
    }

    @Test func propertiesAndMetadata() throws {
        let info = try WebPImageInfo(parsing: bytes)
        print(info.width, info.height, info.compression, info.hasAlpha, info.isAnimated)

        let metadata = try WebPMetadata(parsing: bytes)
        print(metadata.iccProfile?.count ?? 0, metadata.exif?.count ?? 0, metadata.xmp?.count ?? 0)
        #expect(metadata.iccProfile != nil)
    }

    @Test func metadata() throws {
        let metadata = try WebPMetadata(parsing: bytes)

        if let profile = metadata.iccProfile {
            print("ICC profile of \(profile.count) bytes")
        }
    }
}

@Suite("Incremental snippets")
struct IncrementalSnippets {
    /// A file that arrives in three parts.
    private let download = AsyncThrowingStream<ArraySlice<UInt8>, any Error> { continuation in
        let partSize = file.count / 3 + 1
        for start in stride(from: 0, to: file.count, by: partSize) {
            continuation.yield(file[start..<min(start + partSize, file.count)])
        }
        continuation.finish()
    }

    @Test func showWhileArriving() async throws {
        var decoder = WebPIncrementalDecoder()
        var bytes: [UInt8] = []
        for try await part in download {
            bytes += part
            try decoder.update(bytes)
            if let image = decoder.image() {
                show(image)
            }
        }
        #expect(try decoder.image() == WebPDecoder.decode(file))
    }

    @Test func showNewRows() throws {
        let bytes = file
        var decoder = WebPIncrementalDecoder()
        let previousRowCount = decoder.decodedRowCount
        try decoder.update(bytes)
        if decoder.decodedRowCount > previousRowCount, let image = decoder.image() {
            show(image)
        }

        guard let info = decoder.info, decoder.decodedRowCount == info.height else {
            throw IncompleteImage()
        }
    }
}

@Suite("Animation snippets")
struct AnimationSnippets {
    private let bytes = file

    @Test func frames() throws {
        var decoder = try WebPAnimationDecoder(bytes)
        while let frame = try decoder.nextFrame() {
            show(frame.image, for: frame.duration)
        }
        #expect(try decoder.nextFrame() == nil)
    }

    @Test func framesWithTimestamps() throws {
        var decoder = try WebPAnimationDecoder(bytes)

        while let frame = try decoder.nextFrame() {
            show(frame.image, at: frame.timestamp, for: frame.duration)
        }
    }

    @Test func playback() async throws {
        var decoder = try WebPAnimationDecoder(bytes)
        let clock = ContinuousClock()
        let start = clock.now

        while let frame = try decoder.nextFrame() {
            try await clock.sleep(until: start + frame.timestamp)
            show(frame.image)
        }
    }

    @Test func totalDuration() throws {
        let decoder = try WebPAnimationDecoder(bytes)
        let totalDuration = decoder.frames.reduce(Duration.zero) { $0 + $1.duration }
        #expect(totalDuration > .zero)
    }

    @Test func repetition() throws {
        // This file plays three times. The other one repeats forever, so the loop would not end.
        var decoder = try WebPAnimationDecoder(PackageResources.repeating_webp)
        let loopCount = decoder.info.animation?.loopCount ?? 1
        var finishedLoops = 0

        while loopCount == 0 || finishedLoops < loopCount {
            try Task.checkCancellation()
            while let frame = try decoder.nextFrame() {
                show(frame.image, for: frame.duration)
            }
            decoder.reset()
            finishedLoops += 1
        }
        #expect(finishedLoops == 3)
    }
}
