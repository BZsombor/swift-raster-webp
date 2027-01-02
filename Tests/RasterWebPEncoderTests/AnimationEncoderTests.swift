import RasterWebP
import Testing

@testable import RasterWebPEncoder

@Suite("Animation encoder")
struct AnimationEncoderTests {
    static let efforts: [WebPEncodingEffort] = [.fast, .balanced, .best]

    /// Returns a copy of an RGBA image with a rectangle of one color.
    private static func filling(
        _ pixels: [UInt8],
        width: Int,
        _ x: Range<Int>,
        _ y: Range<Int>,
        with color: [UInt8]
    ) -> [UInt8] {
        var pixels = pixels
        for row in y {
            for column in x {
                pixels.replaceSubrange((row * width + column) * 4..<(row * width + column) * 4 + 4, with: color)
            }
        }
        return pixels
    }

    /// Frames of 31 × 23 pixels with every kind of change: opaque, translucent and transparent
    /// pixels, a transparent pixel that only changes its color, and no change at all.
    private static let frames: [[UInt8]] = {
        let base = TestImage.smooth(width: 31, height: 23, seed: 3)
        var frames = [base]
        func append(_ x: Range<Int>, _ y: Range<Int>, _ color: [UInt8]) {
            frames.append(filling(frames[frames.count - 1], width: 31, x, y, with: color))
        }
        append(5..<9, 7..<12, [200, 10, 20, 255])
        append(30..<31, 22..<23, [1, 2, 3, 255])
        append(8..<20, 3..<9, [50, 60, 70, 128])
        append(3..<28, 2..<20, [0, 0, 0, 0])
        append(4..<5, 4..<5, [9, 9, 9, 0])
        frames.append(frames[frames.count - 1])
        frames.append([UInt8](repeating: 0, count: base.count))
        append(11..<14, 11..<14, [90, 80, 70, 255])
        append(11..<14, 11..<14, [0, 0, 0, 0])
        frames.append(base)
        return frames
    }()

    private static func decode(_ file: [UInt8]) throws -> [WebPAnimationFrame] {
        var decoder = try WebPAnimationDecoder(file)
        var frames: [WebPAnimationFrame] = []
        while let frame = try decoder.nextFrame() {
            frames.append(frame)
        }
        return frames
    }

    private static func encode(
        _ frames: [[UInt8]],
        width: Int,
        height: Int,
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws -> [UInt8] {
        var encoder = try WebPAnimationEncoder(width: width, height: height)
        for frame in frames {
            try encoder.appendLossless(frame, duration: .milliseconds(40), options: options)
        }
        return try encoder.finish()
    }

    @Test("Every frame decodes to its pixels", arguments: efforts)
    func roundTrip(effort: WebPEncodingEffort) throws {
        let file = try Self.encode(Self.frames, width: 31, height: 23, options: .init(effort: effort))
        #expect(try Self.decode(file).map(\.image.pixels) == Self.frames)
    }

    @Test("Without transparent colors, only fully transparent pixels change", arguments: efforts)
    func clearedTransparentColor(effort: WebPEncodingEffort) throws {
        let options = WebPLosslessEncodingOptions(effort: effort, preservesTransparentColor: false)
        let file = try Self.encode(Self.frames, width: 31, height: 23, options: options)
        let expected = Self.frames.map { frame in
            var frame = frame
            for index in stride(from: 0, to: frame.count, by: 4) where frame[index + 3] == 0 {
                frame.replaceSubrange(index..<index + 4, with: [0, 0, 0, 0])
            }
            return frame
        }
        #expect(try Self.decode(file).map(\.image.pixels) == expected)
    }

    @Test("Every pixel format and padded rows give the same file")
    func pixelFormats() throws {
        let width = 9
        let height = 7
        let images = [1, 2].map { TestImage.smooth(width: width, height: height, seed: $0) }
        let expected = try Self.encode(images, width: width, height: height)
        let formats: [(WebPPixelFormat, [Int])] = [
            (.rgba8, [0, 1, 2, 3]), (.bgra8, [2, 1, 0, 3]), (.rgb8, [0, 1, 2]), (.bgr8, [2, 1, 0]),
        ]
        for (format, channels) in formats {
            let bytesPerRow = width * channels.count + 5
            var encoder = try WebPAnimationEncoder(width: width, height: height)
            for image in images {
                var pixels: [UInt8] = []
                for row in 0..<height {
                    for column in 0..<width {
                        pixels += channels.map { image[(row * width + column) * 4 + $0] }
                    }
                    pixels += [1, 2, 3, 4, 5]
                }
                try pixels.withUnsafeBufferPointer { buffer in
                    try encoder.appendLossless(
                        buffer.span,
                        bytesPerRow: bytesPerRow,
                        duration: .milliseconds(40),
                        pixelFormat: format
                    )
                }
            }
            #expect(try encoder.finish() == expected)
        }
    }

    @Test("Only the changed area is stored, starting at even coordinates")
    func areas() throws {
        let base = TestImage.smooth(width: 31, height: 23, seed: 4)
        let red: [UInt8] = [255, 0, 0, 255]
        let file = try Self.encode(
            [
                base,
                Self.filling(base, width: 31, 5..<9, 7..<12, with: red),
                Self.filling(base, width: 31, 5..<9, 7..<12, with: red),
                Self.filling(base, width: 31, 30..<31, 22..<23, with: red),
            ],
            width: 31,
            height: 23
        )
        let frames = try WebPAnimationDecoder(file).frames
        #expect(frames.map(\.x) == [0, 4, 0, 4])
        #expect(frames.map(\.y) == [0, 6, 0, 6])
        #expect(frames.map(\.width) == [31, 5, 1, 27])
        #expect(frames.map(\.height) == [23, 6, 1, 17])
        #expect(frames.allSatisfy { $0.disposal == .keep })
    }

    @Test("Scattered changes are blended over the canvas")
    func blending() throws {
        let base = TestImage.noise(width: 64, height: 64, seed: 5).enumerated().map { $0 % 4 == 3 ? 255 : $1 }
        var changed = base
        for index in stride(from: 0, to: base.count, by: 4 * 97) {
            changed[index] ^= 0x55
        }
        let file = try Self.encode([base, changed], width: 64, height: 64)
        let frames = try WebPAnimationDecoder(file).frames
        #expect(frames.map(\.blending) == [.overwrite, .alphaBlend])
        // The file declares the transparent pixels, although every frame is opaque.
        #expect(try WebPImageInfo(parsing: file).hasAlpha)
        #expect(try Self.decode(file).map(\.image.pixels) == [base, changed])
    }

    @Test("A shape that jumps over a transparent canvas clears its old place")
    func disposal() throws {
        let empty = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let blue: [UInt8] = [0, 0, 255, 255]
        let images = [
            Self.filling(empty, width: 64, 0..<8, 0..<8, with: blue),
            Self.filling(empty, width: 64, 56..<64, 56..<64, with: blue), empty,
        ]
        let file = try Self.encode(images, width: 64, height: 64)
        let frames = try WebPAnimationDecoder(file).frames
        #expect(frames.map(\.disposal) == [.background, .background, .keep])
        #expect(frames.map(\.width) == [8, 8, 1])
        #expect(try Self.decode(file).map(\.image.pixels) == images)
    }

    @Test("Rounding errors of durations do not add up")
    func timing() throws {
        var encoder = try WebPAnimationEncoder(width: 1, height: 1)
        for _ in 0..<600 {
            try encoder.appendLossless([1, 2, 3, 255], duration: .seconds(1) / 60)
        }
        #expect(encoder.frameCount == 600)
        let frames = try WebPAnimationDecoder(try encoder.finish()).frames
        #expect(frames.count == 600)
        #expect(Set(frames.map(\.duration)) == [.milliseconds(16), .milliseconds(17)])
        #expect(frames.reduce(.zero) { $0 + $1.duration } == .seconds(10))
    }

    @Test("Whole milliseconds are stored as they are, from none to the most that fit")
    func wholeMilliseconds() throws {
        let durations = [0, 1, 16_777_215, 40, 16_777_215].map { Duration.milliseconds($0) }
        var encoder = try WebPAnimationEncoder(width: 1, height: 1)
        for duration in durations {
            try encoder.appendLossless([1, 2, 3, 255], duration: duration)
        }
        #expect(try WebPAnimationDecoder(try encoder.finish()).frames.map(\.duration) == durations)
    }

    @Test("The chunks are in order and the metadata reads back")
    func container() throws {
        let metadata = WebPMetadata(iccProfile: [1, 2, 3], exif: [4, 5], xmp: [6])
        var encoder = try WebPAnimationEncoder(width: 300, height: 2, loopCount: 65535, metadata: metadata)
        let pixels = TestImage.solid(width: 300, height: 2)
        try encoder.appendLossless(pixels, duration: .zero)
        try encoder.appendLossless(pixels, duration: .zero)
        let file = try encoder.finish()

        let chunks = ContainerTests.chunks(of: file)
        #expect(chunks.map(\.fourCC) == ["VP8X", "ICCP", "ANIM", "ANMF", "ANMF", "EXIF", "XMP "])
        #expect(ContainerTests.value(file, at: 4, byteCount: 4) == file.count - 8)
        #expect(file[chunks[0].offset] == 0x2E)
        #expect(try WebPMetadata(parsing: file) == metadata)

        let info = try WebPImageInfo(parsing: file)
        #expect(info.width == 300 && info.height == 2)
        #expect(!info.hasAlpha)
        #expect(info.compression == .lossless)
        #expect(info.animation?.frameCount == 2)
        #expect(info.animation?.loopCount == 65535)
        #expect(info.animation?.backgroundColor.alpha == 0)
    }

    @Test("A decoded animation encodes again")
    func decodedImages() throws {
        let file = try Self.encode(Self.frames, width: 31, height: 23)
        var encoder = try WebPAnimationEncoder(width: 31, height: 23)
        for frame in try Self.decode(file) {
            try encoder.appendLossless(frame.image, duration: frame.duration)
        }
        #expect(try encoder.finish() == file)
    }

    @Test("Invalid settings are rejected")
    func invalidSettings() throws {
        for (width, height, loopCount, detail) in [
            (0, 1, 0, WebPError.Detail.invalidImageSize), (1, 16384, 0, .invalidImageSize),
            (1, 1, -1, .invalidLoopCount), (1, 1, 65536, .invalidLoopCount),
        ] {
            #expect(throws: WebPError(detail)) {
                try WebPAnimationEncoder(width: width, height: height, loopCount: loopCount)
            }
        }
    }

    @Test("Finishing starts another animation with the same settings")
    func startingOver() throws {
        var encoder = try WebPAnimationEncoder(width: 31, height: 23)
        #expect(throws: WebPError(.noFrames)) { try encoder.finish() }
        let expected = try Self.encode(Self.frames, width: 31, height: 23)
        for _ in 0..<2 {
            for frame in Self.frames {
                try encoder.appendLossless(frame, duration: .milliseconds(40))
            }
            #expect(try encoder.finish() == expected)
            #expect(encoder.frameCount == 0)
        }
        // Without the first frames, the canvas is transparent again and no alpha is left over.
        try encoder.appendLossless(TestImage.solid(width: 31, height: 23), duration: .zero)
        #expect(try !WebPImageInfo(parsing: encoder.finish()).hasAlpha)
    }

    @Test("A rejected frame leaves the encoder as it was")
    func rejectedFrames() throws {
        var encoder = try WebPAnimationEncoder(width: 31, height: 23)
        for frame in Self.frames {
            #expect(throws: WebPError(.invalidDuration)) {
                try encoder.appendLossless(frame, duration: .milliseconds(-1))
            }
            #expect(throws: WebPError(.invalidDuration)) {
                try encoder.appendLossless(frame, duration: .milliseconds(16_777_216))
            }
            #expect(throws: WebPError(.pixelBufferTooSmall)) {
                try encoder.appendLossless(Array(frame.dropLast()), duration: .zero)
            }
            let other = try WebPImage(pixels: frame, width: 23, height: 31)
            #expect(throws: WebPError(.frameImageSizeMismatch)) {
                try encoder.appendLossless(other, duration: .zero)
            }
            let premultiplied = try WebPImage(pixels: frame, width: 31, height: 23, alphaMode: .premultiplied)
            #expect(throws: WebPError(.premultipliedImage)) {
                try encoder.appendLossless(premultiplied, duration: .zero)
            }
            try encoder.appendLossless(frame, duration: .milliseconds(40))
        }
        #expect(try encoder.finish() == Self.encode(Self.frames, width: 31, height: 23))
    }

    @Test("A copy of the encoder continues on its own")
    func copies() throws {
        var encoder = try WebPAnimationEncoder(width: 31, height: 23)
        try encoder.appendLossless(Self.frames[0], duration: .milliseconds(40))
        var copy = encoder
        try encoder.appendLossless(Self.frames[4], duration: .milliseconds(40))
        try encoder.appendLossless([UInt8](repeating: 0, count: 31 * 23 * 4), duration: .milliseconds(40))
        #expect(try copy.finish() == Self.encode([Self.frames[0]], width: 31, height: 23))
    }

    /// The files are the same on every platform, like those of still images.
    @Test(
        "Every file has its recorded hash",
        arguments: zip(efforts, [0x4D1A898F4A178ECC, 0x3B7BDD908E8F666D, 0x1401A3B9E56A18B0] as [UInt64])
    )
    func golden(effort: WebPEncodingEffort, recorded: UInt64) throws {
        let file = try Self.encode(Self.frames, width: 31, height: 23, options: .init(effort: effort))
        let hash = DeterminismTests.fnv1a(file)
        #expect(hash == recorded, "0x\(String(hash, radix: 16, uppercase: true))")
    }
}
