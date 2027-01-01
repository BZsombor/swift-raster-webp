#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
import RasterWebP
import Testing

private func show(_ pixels: Data, for duration: Duration) {}

// WebAssembly runs the tests without a directory for temporary files.
#if !os(WASI)
    @concurrent
    private func loadImage(at url: URL) async throws -> WebPImage {
        let data = try Data(contentsOf: url)
        return try WebPDecoder.decode(data.span)
    }
#endif

@Suite("Foundation snippets")
struct FoundationSnippets {
    #if !os(WASI)
        /// Calls a closure with the URL of a WebP file, which exists only during the call.
        private func withFile(_ body: (URL) async throws -> Void) async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "raster-webp-\(UUID().uuidString).webp")
            try Data(file).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            try await body(url)
        }

        @Test func decodeData() async throws {
            try await withFile { url in
                let data = try Data(contentsOf: url)
                let image = try WebPDecoder.decode(data.span)
                #expect(try image == WebPDecoder.decode(file))
            }
        }

        @Test func decodeAnimationData() async throws {
            try await withFile { url in
                let data = try Data(contentsOf: url)
                var decoder = try WebPAnimationDecoder([UInt8](data))
                #expect(try decoder.nextFrame() != nil)
            }
        }

        @Test func decodeConcurrently() async throws {
            try await withFile { url in
                let image = try await loadImage(at: url)
                #expect(try image == WebPDecoder.decode(file))
            }
        }
    #endif

    @Test func decodeIntoMemory() throws {
        let data = Data(file)
        let info = try WebPImageInfo(parsing: data.span)
        guard info.width <= 8192, info.height <= 8192 else {
            throw ImageTooLarge()
        }

        let bytesPerRow = info.width * 4
        var pixels = Data(count: bytesPerRow * info.height)
        var output = pixels.mutableSpan
        try WebPDecoder.decode(data.span, into: &output, bytesPerRow: bytesPerRow)
        #expect(try [UInt8](pixels) == WebPDecoder.decode(file).pixels)
    }

    @Test func reuseMemoryForFrames() throws {
        var decoder = try WebPAnimationDecoder(file)
        let bytesPerRow = decoder.info.width * 4
        var pixels = Data(count: bytesPerRow * decoder.info.height)

        while true {
            var output = pixels.mutableSpan
            guard let timing = try decoder.nextFrame(into: &output, bytesPerRow: bytesPerRow) else {
                break
            }
            show(pixels, for: timing.duration)
        }
        #expect(pixels.contains { $0 != 0 })
    }
}
