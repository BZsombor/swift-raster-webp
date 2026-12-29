import RasterWebP
import RasterWebPCore
import Testing

@testable import RasterWebPDecoder

/// Inputs of the kinds that caused vulnerabilities in other WebP decoders, and the findings of
/// this package's own audit (`docs/security-audit.md`).
@Suite("Security regressions")
struct SecurityRegressionTests {
    /// The code lengths of a chain: lengths 1, 2, 3 and so on. Without `isComplete`, the last
    /// code has no sibling, which leaves a hole in the tree.
    private func chain(alphabetSize: Int, longest: Int, isComplete: Bool) -> [UInt8] {
        var lengths = [UInt8](repeating: 0, count: alphabetSize)
        for length in 1...longest {
            lengths[length - 1] = UInt8(length)
        }
        if isComplete {
            lengths[longest] = UInt8(longest)
        }
        return lengths
    }

    // CVE-2023-4863: a table of precomputed size was filled from a code that was not a complete
    // tree, before the check of the tree had finished.
    @Test func unbalancedCodesWriteNoTable() throws {
        for longest in 2...15 {
            let lengths = chain(alphabetSize: 40, longest: longest, isComplete: false)
            let error = #expect(throws: WebPError.self) {
                try PrefixCodeBuilder.validate(lengths, symbolCount: 40)
            }
            #expect(error?.kind == .malformedBitstream)
            let complete = chain(alphabetSize: 40, longest: longest, isComplete: true)
            #expect(try PrefixCodeBuilder.validate(complete, symbolCount: 40).longestCode == longest)
        }
    }

    // The same bug through a whole file: full tables for four codes, then the broken fifth one.
    @Test func unbalancedDistanceCodeAfterFullTablesIsRejected() {
        let file = VP8LFile.make(width: 4, height: 4) { writer in
            writer.writePlainImageHeader()
            writer.writeUniformCode(symbols: Set(0..<256), length: 8, alphabetSize: 280)
            for _ in 0..<3 {
                writer.writeUniformCode(symbols: Set(0..<256), length: 8, alphabetSize: 256)
            }
            // 33 codes of length 5 need more than the whole code space.
            writer.writeUniformCode(symbols: Set(0..<33), length: 5, alphabetSize: 40)
            for _ in 0..<32 {
                writer.write(0, bits: 32)
            }
        }
        let error = #expect(throws: WebPError.self) { try WebPDecoder.decode(file) }
        #expect(error?.kind == .malformedBitstream)
    }

    @Test func tablesStayWithinTheirBound() throws {
        // Every entry of a secondary table belongs to a leaf, except in the tables where the
        // code length changes, of which there are at most seven with up to 128 entries.
        var generator = SplitMix64(state: 0x4863)
        for symbolCount in [2, 19, 40, 256, 280, 2328] {
            for _ in 0..<50 {
                var leaves: [UInt8] = [0]
                while leaves.count < symbolCount {
                    // Splitting recent leaves first makes deep, unbalanced trees.
                    let back = generator.next(below: min(leaves.count, 1 + generator.next(below: 64)))
                    let index = leaves.count - 1 - back
                    guard leaves[index] < 15 else {
                        leaves.swapAt(index, generator.next(below: leaves.count))
                        continue
                    }
                    leaves[index] += 1
                    leaves.append(leaves[index])
                }
                let shape = try PrefixCodeBuilder.validate(leaves, symbolCount: symbolCount)
                var builder = PrefixCodeBuilder()
                var table = PrefixTable()
                var budget = MemoryBudget(limit: 1 << 20)
                _ = try builder.build(leaves, symbolCount: symbolCount, shape: shape, into: &table, budget: &budget)
                #expect(table.entries.count <= symbolCount + 256 + 7 * 128)
            }
        }
    }

    // CVE-2020-36332: a small file made the decoder allocate too much memory.
    @Test func tableGrowthIsReservedBeforeItHappens() throws {
        let lengths = [UInt8](repeating: 8, count: 256)
        let shape = try PrefixCodeBuilder.validate(lengths, symbolCount: 256)
        var builder = PrefixCodeBuilder()
        var table = PrefixTable()

        // The first table needs 256 entries. The second one doubles the storage while the old
        // one still exists, so both count.
        var budget = MemoryBudget(limit: 256 * 4)
        _ = try builder.build(lengths, symbolCount: 256, shape: shape, into: &table, budget: &budget)
        let error = #expect(throws: WebPError.self) {
            try builder.build(lengths, symbolCount: 256, shape: shape, into: &table, budget: &budget)
        }
        #expect(error?.kind == .limitExceeded)

        budget = MemoryBudget(limit: 512 * 4)
        _ = try builder.build(lengths, symbolCount: 256, shape: shape, into: &table, budget: &budget)
        #expect(throws: WebPError.self) { try budget.reserve(count: 1, elementSize: 1) }
        #expect(table.entries.count == 512)
    }

    @Test func tinyFilesThatDeclareHugeImagesMeetTheLimits() {
        let file = VP8LFile.make(width: 16384, height: 16384) { writer in
            writer.writePlainImageHeader()
            writer.writeSingleSymbolCode(1)
            writer.writeConstantCodes()
        }
        var options = WebPDecodingOptions()
        options.limits.maximumMemoryByteCount = 16384 * 16384 * 4 - 1
        for limits in [WebPDecodingLimits(), options.limits, WebPDecodingLimits(maximumPixelCount: 1 << 20)] {
            options.limits = limits
            let error = #expect(throws: WebPError.self) { try WebPDecoder.decode(file, options: options) }
            #expect(error?.kind == .limitExceeded)
        }
    }

    // CVE-2018-25009, CVE-2018-25012, CVE-2020-36330 and CVE-2020-36331: fields were read from
    // chunks that were too short to hold them.
    @Test func everyShorterChunkIsHandled() {
        for bytes in [
            PackageResources.anim_lossy_alpha_webp, PackageResources.lossy_alpha_gradient_webp,
            PackageResources.anim_metadata_webp, PackageResources.extended_webp,
        ] {
            var offset = 12
            while offset + 8 <= bytes.count {
                let size = (0..<4).reduce(0) { $0 | Int(bytes[offset + 4 + $1]) << (8 * $1) }
                for shorter in 0..<min(size, 40) {
                    let padded = shorter + shorter % 2
                    var file = Array(bytes[..<(offset + 8 + shorter)])
                    file += [UInt8](repeating: 0, count: padded - shorter)
                    file += bytes[min(offset + 8 + size + size % 2, bytes.count)...]
                    for index in 0..<4 {
                        file[offset + 4 + index] = UInt8(truncatingIfNeeded: shorter >> (8 * index))
                        file[4 + index] = UInt8(truncatingIfNeeded: (file.count - 8) >> (8 * index))
                    }
                    // Reading must end with a result or an error, never with a trap.
                    _ = try? WebPMetadata(parsing: file)
                    _ = try? WebPDecoder.decode(file)
                    if var decoder = try? WebPAnimationDecoder(file) {
                        while (try? decoder.nextFrame()) != nil {}
                    }
                }
                offset += 8 + size + size % 2
            }
        }
    }

    // CVE-2018-25010 and CVE-2018-25013: the alpha filters ran over a plane that was too short.
    @Test(arguments: 0..<4)
    func shortAlphaPlanesAreRejected(filter: UInt8) throws {
        for (width, height) in [(1, 1), (1, 9), (9, 1), (7, 5)] {
            let plane = [filter << 2] + [UInt8](repeating: 200, count: width * height)
            var pixels = [UInt32](repeating: 0, count: width * height)
            func decode(_ payload: [UInt8]) throws {
                try payload.withElementSpan { (input) throws(WebPError) in
                    try pixels.withMutableElementSpan { (output) throws(WebPError) in
                        try AlphaDecoder.decode(
                            input: input,
                            payload: 0..<input.count,
                            width: width,
                            height: height,
                            budget: MemoryBudget(limit: 1 << 20),
                            into: &output
                        )
                    }
                }
            }
            try decode(plane)
            #expect(throws: WebPError.self) { try decode(plane.dropLast()) }
            // A lossless stream that ends early.
            #expect(throws: WebPError.self) { try decode([filter << 2 | 1]) }
        }
    }

    // CVE-2020-36328: the check of the caller's buffer let a too small one pass.
    @Test(arguments: [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8])
    func outputOneByteTooSmallIsRejected(format: WebPPixelFormat) throws {
        let file = PackageResources.lossy_odd_size_webp
        let info = try WebPImageInfo(parsing: file)
        let rowSize = info.width * format.bytesPerPixel
        for bytesPerRow in [rowSize, rowSize + 5, Int.max / 2, Int.max] {
            let needed = bytesPerRow > rowSize + 5 ? 1 << 16 : (info.height - 1) * bytesPerRow + rowSize
            var output = [UInt8](repeating: 0, count: needed - 1)
            #expect(throws: WebPError.self) {
                try file.withElementSpan { (input) throws(WebPError) in
                    try output.withMutableElementSpan { (span) throws(WebPError) in
                        try WebPDecoder.decode(
                            input,
                            into: &span,
                            bytesPerRow: bytesPerRow,
                            options: WebPDecodingOptions(pixelFormat: format)
                        )
                    }
                }
            }
            #expect(output.allSatisfy { $0 == 0 })
        }
    }

    // Audit finding: tiny frames on a huge canvas cost far more work than their own pixels.
    @Test func tinyFramesCountForPartOfTheCanvas() throws {
        let pixel = try WebPEncoder.encodeLossless([1, 2, 3, 255], width: 1, height: 1)
        let frame = TestFrame(image: pixel, width: 1, height: 1)

        // A canvas of 160 by 160 pixels, of which 1/16 is 1,600 pixels.
        let small = animation(of: [TestFrame](repeating: frame, count: 3), width: 160, height: 160)
        var options = WebPDecodingOptions()
        options.limits.maximumAnimationPixelCount = 3 * 1_600
        var decoder = try WebPAnimationDecoder(small, options: options)
        for _ in 0..<3 {
            #expect(try decoder.nextFrame() != nil)
        }
        options.limits.maximumAnimationPixelCount -= 1
        let error = #expect(throws: WebPError.self) { try WebPAnimationDecoder(small, options: options) }
        #expect(error?.kind == .limitExceeded)

        // The file of the audit: 65,536 frames of one pixel on a canvas of 256 megapixels.
        let hostile = animation(of: [TestFrame](repeating: frame, count: 65_536), width: 16_000, height: 16_000)
        #expect(hostile.count < 4_000_000)
        let hostileError = #expect(throws: WebPError.self) { try WebPAnimationDecoder(hostile) }
        #expect(hostileError?.kind == .limitExceeded)
    }

    // Audit finding: a still image reported its error only once.
    @Test func damagedStillImageKeepsItsError() throws {
        var file = PackageResources.gradient_webp
        for index in 25..<file.count {
            file[index] = 0xFF
        }
        var decoder = try WebPAnimationDecoder(file)
        for _ in 0..<2 {
            let first = #expect(throws: WebPError.self) { try decoder.nextFrame() }
            let second = #expect(throws: WebPError.self) { try decoder.nextFrame() }
            #expect(first != nil && first == second)
            decoder.reset()
        }

        let bytesPerRow = decoder.info.width * 4
        var output = [UInt8](repeating: 0, count: bytesPerRow * decoder.info.height)
        for _ in 0..<2 {
            #expect(throws: WebPError.self) {
                try output.withMutableElementSpan { (span) throws(WebPError) in
                    _ = try decoder.nextFrame(into: &span, bytesPerRow: bytesPerRow)
                }
            }
        }
    }
}
