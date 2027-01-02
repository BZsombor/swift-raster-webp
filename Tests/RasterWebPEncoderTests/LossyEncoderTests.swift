import Foundation
import RasterWebP
import Testing

@testable import RasterWebPCore
@testable import RasterWebPDecoder
@testable import RasterWebPEncoder

@Suite("Lossy encoder")
struct LossyEncoderTests {
    /// An image that looks a little like a photo: smooth shapes, edges, texture and noise.
    static func scene(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        let discs = (0..<6).map { _ in
            (
                x: generator.next(below: width), y: generator.next(below: height),
                radius: 1 + generator.next(below: max(width, height)),
                color: [generator.next(below: 200), generator.next(below: 200), generator.next(below: 200)],
                texture: generator.next(below: 3) * 12
            )
        }
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                var color = [x * 100 / width + 60, y * 100 / height + 60, 120]
                for disc in discs {
                    let distance = (x - disc.x) * (x - disc.x) + (y - disc.y) * (y - disc.y)
                    if distance < disc.radius * disc.radius {
                        let texture = (x / 3 + y / 2) % 2 * disc.texture
                        // The product does not fit in 32 bits for the widest images.
                        let shade = Int(Int64(distance) * 30 / Int64(disc.radius * disc.radius))
                        color = disc.color.map { $0 + texture + shade }
                    }
                }
                pixels += color.map { UInt8(min($0 + generator.next(below: 5), 255)) } + [255]
            }
        }
        return pixels
    }

    static let efforts: [WebPEncodingEffort] = [.fast, .balanced, .best]

    /// The encoder predicts from the pixels that it expects a decoder to have. Without the loop
    /// filter, the decoded planes must contain them.
    @Test(arguments: efforts.indices)
    func reconstructionMatchesTheDecoder(effort: Int) throws {
        for (trial, size) in [(16, 16), (17, 33), (100, 75), (160, 96), (1, 1), (250, 40)].enumerated() {
            for quality in [0, 30, 75, 95, 100] {
                let (width, height) = size
                let pixels =
                    trial % 2 == 0
                    ? Self.scene(width: width, height: height, seed: UInt64(trial))
                    : TestImage.noise(width: width, height: height, seed: UInt64(trial))
                try Self.checkReconstruction(
                    pixels,
                    width: width,
                    height: height,
                    quality: quality,
                    effort: Self.efforts[effort]
                )
            }
        }
    }

    /// Rounding errors of the same sign in neighboring blocks must not tint a smooth area.
    @Test(arguments: efforts)
    func smoothAreasKeepTheirColor(effort: WebPEncodingEffort) throws {
        let (width, height, area) = (384, 256, 64)
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                pixels += [UInt8(60 + (x + y) / 8), UInt8(100 + (x + 2 * y) / 10), UInt8(160 + y / 8), 255]
            }
        }
        let options = WebPLossyEncodingOptions(quality: 40, effort: effort)
        let file = try WebPEncoder.encodeLossy(pixels, width: width, height: height, options: options)
        let decoded = try WebPDecoder.decode(file).pixels

        var squares = 0.0
        for top in stride(from: 0, to: height, by: area) {
            for left in stride(from: 0, to: width, by: area) {
                for channel in 0..<3 {
                    var sum = 0
                    for y in top..<(top + area) {
                        for x in left..<(left + area) {
                            let index = (y * width + x) * 4 + channel
                            sum += Int(decoded[index]) - Int(pixels[index])
                        }
                    }
                    let mean = Double(sum) / Double(area * area)
                    squares += mean * mean
                }
            }
        }
        let areaCount = (width / area) * (height / area)
        let error = (squares / Double(3 * areaCount)).squareRoot()
        #expect(error < 1.2)
    }

    static func checkReconstruction(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        quality: Int,
        effort: WebPEncodingEffort
    ) throws {
        let configuration = LossyEncoder.Configuration(effort)
        let (columnCount, rowCount) = ((width + 15) / 16, (height + 15) / 16)
        var rows = MacroblockRow(width: width, height: height, bytesPerRow: width * 4, format: .rgba8)
        var generator = SplitMix64(state: UInt64(quality))
        let activities = (0..<(columnCount * rowCount)).map { _ in UInt8(generator.next(below: 200)) }
        let segments = Segments(
            quantizer: BaseQuantizer(quality: quality),
            activities: activities,
            weight: configuration.activityWeight
        )
        var encoder = MacroblockEncoder(
            columnCount: columnCount,
            effort: .init(
                subblockCandidates: configuration.subblockCandidates,
                optimizesLevels: configuration.optimizesLevels,
                modePrice: 1
            )
        )
        var store = MacroblockStore()
        var bottomLuma: [[PixelEdge]] = []
        var bottomChroma: [[PixelEdge]] = []
        pixels.withElementSpan { pixels in
            for row in 0..<rowCount {
                rows.load(row, from: pixels)
                encoder.encode(
                    rows,
                    row: row,
                    segments: activities[(row * columnCount)...].prefix(columnCount).map {
                        segments.segmentOfActivity[Int($0)]
                    },
                    quantizers: segments.quantizerIndexes.map { SegmentQuantizer(index: $0) },
                    into: &store
                )
                bottomLuma.append(encoder.lumaAbove)
                bottomChroma.append(encoder.chromaAbove)
            }
        }
        var frame: [UInt8] = []
        let writer = FrameWriter(
            width: width,
            height: height,
            store: store,
            segments: segments,
            skipsEmptyMacroblocks: true,
            filterStrength: 0
        )
        #expect(writer.write(to: &frame))

        var budget = MemoryBudget(limit: 1 << 30)
        let planes = try frame.withElementSpan { (input) throws(WebPError) in
            try LossyDecoder.decodePlanes(
                input: input,
                payload: 0..<frame.count,
                width: width,
                height: height,
                budget: &budget
            )
        }
        for row in 0..<rowCount {
            let luma = planes.y[((row * 16 + 15) * planes.lumaStride)...].prefix(planes.lumaStride)
            #expect(
                Array(luma) == bottomLuma[row].flatMap { edge in (0..<4).map { edge[$0] } },
                "\(width)x\(height) q\(quality) row \(row) \(segments.quantizerIndexes) \(store.emptyCount) \(store.modes.count)"
            )
            for (plane, first) in [(planes.u, 0), (planes.v, 2)] {
                let chroma = plane[((row * 8 + 7) * planes.chromaStride)...].prefix(planes.chromaStride)
                let expected = (0..<columnCount).flatMap { column in
                    (0..<8).map { bottomChroma[row][column * 4 + first + $0 / 4][$0 % 4] }
                }
                #expect(Array(chroma) == expected)
            }
        }
    }

    @Test func filesDecode() throws {
        for (index, size) in [(1, 1), (15, 17), (64, 64), (130, 90)].enumerated() {
            let (width, height) = size
            for effort in Self.efforts {
                let pixels = Self.scene(width: width, height: height, seed: UInt64(index))
                let file = try WebPEncoder.encodeLossy(
                    pixels,
                    width: width,
                    height: height,
                    options: WebPLossyEncodingOptions(effort: effort)
                )
                let image = try WebPDecoder.decode(file)
                #expect(image.width == width && image.height == height)
                // Small images of strong colors lose the most when chroma is stored at half the resolution.
                #expect(Self.psnr(image.pixels, pixels) > (width == 15 ? 20 : 30))
            }
        }
    }

    /// Every value of alpha, also with odd sizes and padding, and every pixel format.
    @Test(arguments: [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8])
    func alphaIsExact(format: WebPPixelFormat) throws {
        let size = format.bytesPerPixel
        for (width, height) in [(1, 1), (3, 70), (33, 17), (64, 48)] {
            var pixels: [UInt8] = []
            var alpha: [UInt8] = []
            for index in 0..<(width * height) {
                let value = UInt8(truncatingIfNeeded: index * 7)
                pixels += [200, 100, 50, value].prefix(size)
                alpha.append(size == 4 ? value : 255)
                if index % width == width - 1 { pixels += [9, 9, 9, 9, 9] }
            }
            let bytesPerRow = width * size + 5
            for effort in Self.efforts {
                let file = try pixels.withElementSpan { (span) throws(WebPError) in
                    try WebPEncoder.encodeLossy(
                        span,
                        width: width,
                        height: height,
                        bytesPerRow: bytesPerRow,
                        pixelFormat: format,
                        options: WebPLossyEncodingOptions(effort: effort)
                    )
                }
                #expect(try WebPImageInfo(parsing: file).hasAlpha == (size == 4))
                let image = try WebPDecoder.decode(file)
                #expect(stride(from: 3, to: image.pixels.count, by: 4).map { image.pixels[$0] } == alpha)
            }
        }
    }

    /// Colors that nobody sees must not cost bits or change the visible pixels.
    @Test func hiddenColorsDoNotMatter() throws {
        let (width, height) = (90, 70)
        var clean = Self.scene(width: width, height: height, seed: 5)
        var noisy = clean
        let noise = TestImage.noise(width: width, height: height, seed: 6)
        for index in 0..<(width * height) where (index / 5) % 3 == 0 {
            for channel in 0..<3 {
                clean[index * 4 + channel] = 0
                noisy[index * 4 + channel] = noise[index * 4 + channel]
            }
            clean[index * 4 + 3] = 0
            noisy[index * 4 + 3] = 0
        }
        #expect(
            try WebPEncoder.encodeLossy(clean, width: width, height: height)
                == WebPEncoder.encodeLossy(noisy, width: width, height: height)
        )

        let invisible = [UInt8](repeating: 0, count: width * height * 4)
        let file = try WebPEncoder.encodeLossy(invisible, width: width, height: height)
        #expect(file.count < 150)
        #expect(try WebPDecoder.decode(file).pixels.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 0 })
    }

    @Test func extremeSizesDecode() throws {
        for (width, height) in [(16383, 1), (1, 16383), (2, 2), (31, 1)] {
            for effort in [WebPEncodingEffort.fast, .best] {
                let pixels = Self.scene(width: width, height: height, seed: 9)
                let file = try WebPEncoder.encodeLossy(
                    pixels,
                    width: width,
                    height: height,
                    options: WebPLossyEncodingOptions(effort: effort)
                )
                let image = try WebPDecoder.decode(file)
                #expect(image.width == width && image.height == height)
                #expect(Self.psnr(image.pixels, pixels) > 15)
            }
        }
    }

    /// Every step that makes the modes of a too large image simpler produces a valid file.
    @Test func firstPartitionStaysBelowItsLimit() throws {
        let (width, height) = (200, 150)
        let pixels = Self.scene(width: width, height: height, seed: 3)
        var sizes: Set<Int> = []
        for limit in [1 << 19 - 1, 232, 213, 170] {
            let file = try pixels.withElementSpan { (span) throws(WebPError) in
                try LossyEncoder.encode(
                    span,
                    width: width,
                    height: height,
                    bytesPerRow: width * 4,
                    format: .rgba8,
                    metadata: WebPMetadata(),
                    options: WebPLossyEncodingOptions(),
                    maximumFirstPartitionSize: limit
                )
            }
            // The frame tag follows the headers of the file and the chunk.
            let size = (Int(file[20]) | Int(file[21]) << 8 | Int(file[22]) << 16) >> 5
            #expect(size <= limit)
            sizes.insert(size)
            #expect(Self.psnr(try WebPDecoder.decode(file).pixels, pixels) > 28, "\(limit)")
        }
        #expect(sizes.count == 4, "\(sizes)")
    }

    @Test func invalidInputIsRejected() {
        #expect(throws: WebPError.self) { try WebPEncoder.encodeLossy([], width: 0, height: 0) }
        #expect(throws: WebPError.self) { try WebPEncoder.encodeLossy([1, 2, 3], width: 1, height: 1) }
        #expect(throws: WebPError.self) {
            try WebPEncoder.encodeLossy([UInt8](repeating: 0, count: 16384 * 4), width: 16384, height: 1)
        }
    }

    static func psnr(_ first: [UInt8], _ second: [UInt8]) -> Double {
        var error = 0
        for index in first.indices where index % 4 != 3 {
            let difference = Int(first[index]) - Int(second[index])
            error += difference * difference
        }
        return error == 0 ? 99 : 10 * log10(255 * 255 * Double(first.count / 4 * 3) / Double(error))
    }
}
