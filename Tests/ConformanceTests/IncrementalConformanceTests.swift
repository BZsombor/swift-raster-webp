#if canImport(Foundation)
    import Foundation
    import RasterWebP
    import Testing

    private let corpusFiles: [URL] = {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".corpus/libwebp-test-data")
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (files ?? [])
            .filter { $0.pathExtension == "webp" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }()

    @Suite("Incremental conformance")
    struct IncrementalConformanceTests {
        /// Every corpus file arrives in steps of random sizes, and the rows must match those of
        /// decoding it at once, which the other tests compare with libwebp.
        @Test(.enabled(if: !corpusFiles.isEmpty, "Run Scripts/fetch-corpus.sh first"))
        func stepsMatchDecodingAtOnce() throws {
            #expect(corpusFiles.count == 131)
            var generator = SeededGenerator(state: 0x57E9)
            for file in corpusFiles {
                let name = file.lastPathComponent
                let bytes = try [UInt8](Data(contentsOf: file))
                let complete = try WebPDecoder.decode(bytes)
                var decoder = WebPIncrementalDecoder()
                var end = 0
                while end < bytes.count {
                    // Larger files would make the test slow in a debug build.
                    let largestStep = bytes.count > 1_000_000 ? bytes.count / 2 : 1 + bytes.count / 6
                    end += Int.random(in: 1...largestStep, using: &generator)
                    try decoder.update(Array(bytes.prefix(end)))
                    guard let image = decoder.image() else {
                        continue
                    }
                    let finished = decoder.decodedRowCount * complete.bytesPerRow
                    #expect(image.pixels[..<finished] == complete.pixels[..<finished], "\(name) at \(end)")
                }
                #expect(decoder.image() == complete, "\(name)")
            }
        }
    }

    /// A small generator with a fixed seed, so that failures reproduce.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 31)
        }
    }
#endif
