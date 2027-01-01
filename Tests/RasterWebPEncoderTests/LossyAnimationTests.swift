import RasterWebP
import Testing

@testable import RasterWebPEncoder

@Suite("Lossy animation encoder")
struct LossyAnimationTests {
    private static let width = 64
    private static let height = 48

    /// An opaque image like a photo, without noise.
    private static let photo = LossyEncoderTests.scene(width: width, height: height, seed: 21)

    private static func filling(
        _ pixels: [UInt8],
        _ x: Range<Int>,
        _ y: Range<Int>,
        with color: [UInt8]
    ) -> [UInt8] {
        AnimationEncoderTests.filling(pixels, width: width, x, y, with: color)
    }

    /// Adds a number to the color channels of a rectangle.
    private static func adding(_ value: Int, to pixels: [UInt8], _ x: Range<Int>, _ y: Range<Int>) -> [UInt8] {
        var pixels = pixels
        for row in y {
            for column in x {
                for channel in 0..<3 {
                    let index = (row * width + column) * 4 + channel
                    pixels[index] = UInt8(clamping: Int(pixels[index]) + value)
                }
            }
        }
        return pixels
    }

    private static func encode(_ frames: [[UInt8]], quality: Int = 75) throws -> [UInt8] {
        var encoder = try WebPAnimationEncoder(width: width, height: height)
        for frame in frames {
            try encoder.appendLossy(frame, duration: .milliseconds(40), options: .init(quality: quality))
        }
        return try encoder.finish()
    }

    private static func alpha(_ pixels: [UInt8]) -> [UInt8] {
        stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    /// Every frame is lossy or lossless, in all orders.
    @Test("Lossless frames and alpha are exact in every mix", arguments: 0..<8)
    func mixedFrames(pattern: Int) throws {
        let frames = AnimationEncoderTests.frames
        for quality in [0, 75, 100] {
            var encoder = try WebPAnimationEncoder(width: 31, height: 23)
            func isLossy(_ index: Int) -> Bool { pattern >> (index % 3) & 1 == 1 }
            for (index, frame) in frames.enumerated() {
                if isLossy(index) {
                    try encoder.appendLossy(frame, duration: .milliseconds(40), options: .init(quality: quality))
                } else {
                    try encoder.appendLossless(frame, duration: .milliseconds(40))
                }
            }
            let shown = try AnimationEncoderTests.decode(try encoder.finish()).map(\.image.pixels)
            #expect(shown.count == frames.count)
            for (index, (shown, frame)) in zip(shown, frames).enumerated() {
                if isLossy(index) {
                    #expect(Self.alpha(shown) == Self.alpha(frame), "\(index)")
                } else {
                    #expect(shown == frame, "\(index)")
                }
            }
        }
    }

    @Test("A lossless frame stores what lossy frames changed, but only once")
    func exactAfterLossy() throws {
        let photo = Self.photo
        var encoder = try WebPAnimationEncoder(width: Self.width, height: Self.height)
        try encoder.appendLossless(photo, duration: .zero)
        let changed = Self.filling(photo, 10..<20, 10..<20, with: [250, 20, 20, 255])
        try encoder.appendLossy(changed, duration: .zero)
        #expect(encoder.inexactArea == FrameArea(x: 8, y: 8, width: 16, height: 16))
        try encoder.appendLossless(changed, duration: .zero)
        try encoder.appendLossless(changed, duration: .zero)
        #expect(encoder.inexactArea == nil)
        let file = try encoder.finish()
        #expect(try WebPAnimationDecoder(file).frames.map(\.width) == [64, 16, 16, 1])
        let shown = try AnimationEncoderTests.decode(file).map(\.image.pixels)
        #expect(shown[0] == photo && shown[2] == changed && shown[3] == changed)
    }

    @Test("Noise is not stored, and the canvas stays as it is")
    func noise() throws {
        var generator = SplitMix64(state: 7)
        let frames = (0..<5).map { _ in
            Self.photo.enumerated().map { index, value in
                index % 4 == 3 ? value : UInt8(clamping: Int(value) + generator.next(below: 5) - 2)
            }
        }
        let file = try Self.encode(frames)
        #expect(try WebPAnimationDecoder(file).frames.map(\.width) == [64, 1, 1, 1, 1])
        let shown = try AnimationEncoderTests.decode(file).map(\.image.pixels)
        #expect(shown.allSatisfy { $0 == shown[0] })
        // At the best quality, nothing is left out.
        #expect(try WebPAnimationDecoder(Self.encode(frames, quality: 100)).frames.map(\.width).min() == 64)
    }

    @Test("A faint highlight is stored, and small changes add up until they are")
    func faintChanges() throws {
        let highlight = Self.adding(4, to: Self.photo, 16..<48, 16..<32)
        let frame = try WebPAnimationDecoder(Self.encode([Self.photo, highlight])).frames[1]
        #expect(frame.x == 16 && frame.y == 16 && frame.width == 32 && frame.height == 16)

        // Gray gets brighter by 1 per frame, from 60 to 180.
        let frames = (60...180).map { value -> [UInt8] in
            (0..<Self.width * Self.height).flatMap { _ in [UInt8(value), UInt8(value), UInt8(value), 255] }
        }
        let file = try Self.encode(frames)
        #expect(try WebPAnimationDecoder(file).frames.contains { $0.width == 1 })
        for (index, shown) in try AnimationEncoderTests.decode(file).enumerated() {
            let error = zip(shown.image.pixels, frames[index]).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(error <= 5, "\(index)")
        }
    }

    @Test("Only changed cells are stored, and the others stay the same")
    func areas() throws {
        let red: [UInt8] = [255, 0, 0, 255]
        var changed = Self.filling(Self.photo, 1..<2, 2..<3, with: red)
        changed = Self.filling(changed, 60..<62, 45..<47, with: red)
        let file = try Self.encode([Self.photo, Self.filling(Self.photo, 20..<30, 9..<20, with: red), changed])
        let frames = try WebPAnimationDecoder(file).frames
        #expect(frames.map(\.x) == [0, 16, 0])
        #expect(frames.map(\.y) == [0, 8, 0])
        #expect(frames.map(\.width) == [64, 16, 64])
        #expect(frames.map(\.height) == [48, 16, 48])
        // Few cells change in the last frame, so it is blended.
        #expect(frames.map(\.blending) == [.overwrite, .overwrite, .alphaBlend])

        let shown = try AnimationEncoderTests.decode(file).map(\.image.pixels)
        for index in shown[0].indices where index / 4 / Self.width >= 24 && index / 4 % Self.width < 56 {
            #expect(shown[1][index] == shown[0][index] && shown[2][index] == shown[0][index])
        }
    }

    @Test("A shape that jumps over a transparent canvas clears its old place")
    func disposal() throws {
        let empty = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        let images = [
            Self.filling(empty, 0..<8, 0..<8, with: [0, 0, 255, 255]),
            Self.filling(empty, 56..<64, 40..<48, with: [0, 0, 255, 128]), empty,
        ]
        let file = try Self.encode(images)
        let frames = try WebPAnimationDecoder(file).frames
        #expect(frames.map(\.disposal) == [.background, .background, .keep])
        #expect(frames.map(\.width) == [8, 8, 1])
        #expect(try AnimationEncoderTests.decode(file).map { Self.alpha($0.image.pixels) } == images.map(Self.alpha))
    }

    @Test("The color of transparent pixels does not count as a change")
    func transparentColor() throws {
        let first = Self.filling(Self.photo, 0..<30, 0..<30, with: [0, 0, 0, 0])
        let second = Self.filling(Self.photo, 0..<30, 0..<30, with: [200, 100, 50, 0])
        #expect(try WebPAnimationDecoder(Self.encode([first, second])).frames.map(\.width) == [64, 1])
    }

    @Test("Every canvas size works", arguments: [(1, 1), (7, 9), (8, 8), (9, 1), (17, 33)])
    func sizes(width: Int, height: Int) throws {
        var encoder = try WebPAnimationEncoder(width: width, height: height)
        let frames = [1, 2, 2].map { seed in LossyEncoderTests.scene(width: width, height: height, seed: seed) }
        for frame in frames {
            try encoder.appendLossy(frame, duration: .milliseconds(10))
        }
        let shown = try AnimationEncoderTests.decode(try encoder.finish())
        #expect(shown.count == 3)
        #expect(shown[1].image.pixels == shown[2].image.pixels)
    }

    @Test("Every pixel format and padded rows give the same file")
    func pixelFormats() throws {
        let images = [Self.photo, Self.filling(Self.photo, 0..<9, 0..<9, with: [9, 200, 9, 255])]
        let expected = try Self.encode(images)
        let formats: [(WebPPixelFormat, [Int])] = [(.bgra8, [2, 1, 0, 3]), (.rgb8, [0, 1, 2]), (.bgr8, [2, 1, 0])]
        for (format, channels) in formats {
            let bytesPerRow = Self.width * channels.count + 3
            var encoder = try WebPAnimationEncoder(width: Self.width, height: Self.height)
            for image in images {
                var pixels: [UInt8] = []
                for row in 0..<Self.height {
                    for column in 0..<Self.width {
                        pixels += channels.map { image[(row * Self.width + column) * 4 + $0] }
                    }
                    pixels += [1, 2, 3]
                }
                try pixels.withUnsafeBufferPointer { buffer in
                    try encoder.appendLossy(
                        buffer.span,
                        bytesPerRow: bytesPerRow,
                        duration: .milliseconds(40),
                        pixelFormat: format
                    )
                }
            }
            #expect(try encoder.finish() == expected)
        }
        var encoder = try WebPAnimationEncoder(width: Self.width, height: Self.height)
        for image in images {
            let image = try WebPImage(pixels: image, width: Self.width, height: Self.height)
            try encoder.appendLossy(image, duration: .milliseconds(40))
        }
        #expect(try encoder.finish() == expected)
    }

    @Test("A rejected frame leaves the encoder as it was, and finishing starts over")
    func rejectedFrames() throws {
        let frames = [Self.photo, Self.filling(Self.photo, 5..<30, 5..<30, with: [0, 0, 0, 0]), Self.photo]
        var encoder = try WebPAnimationEncoder(width: Self.width, height: Self.height)
        for _ in 0..<2 {
            for frame in frames {
                #expect(throws: WebPError(.invalidDuration)) {
                    try encoder.appendLossy(frame, duration: .milliseconds(-1))
                }
                #expect(throws: WebPError(.pixelBufferTooSmall)) {
                    try encoder.appendLossy(Array(frame.dropLast()), duration: .zero)
                }
                let other = try WebPImage(pixels: frame, width: Self.height, height: Self.width)
                #expect(throws: WebPError(.frameImageSizeMismatch)) {
                    try encoder.appendLossy(other, duration: .zero)
                }
                let premultiplied = try WebPImage(
                    pixels: frame,
                    width: Self.width,
                    height: Self.height,
                    alphaMode: .premultiplied
                )
                #expect(throws: WebPError(.premultipliedImage)) {
                    try encoder.appendLossy(premultiplied, duration: .zero)
                }
                try encoder.appendLossy(frame, duration: .milliseconds(40))
            }
            #expect(try encoder.finish() == Self.encode(frames))
            #expect(encoder.inexactArea == nil)
        }
    }

    /// The files are the same on every platform, like those of still images.
    @Test(
        "Every file has its recorded hash",
        arguments: zip(
            AnimationEncoderTests.efforts,
            [0xBB2B5893B211FD6A, 0x24E3DF16C24A979C, 0x95F6AC538DBEC002] as [UInt64]
        )
    )
    func golden(effort: WebPEncodingEffort, recorded: UInt64) throws {
        var encoder = try WebPAnimationEncoder(width: 31, height: 23)
        for (index, frame) in AnimationEncoderTests.frames.enumerated() {
            let options = WebPLossyEncodingOptions(quality: 40 + 5 * index, effort: effort)
            try encoder.appendLossy(frame, duration: .milliseconds(40), options: options)
        }
        let hash = DeterminismTests.fnv1a(try encoder.finish())
        #expect(hash == recorded, "0x\(String(hash, radix: 16, uppercase: true))")
    }
}
