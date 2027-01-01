#if canImport(CoreGraphics) && canImport(ImageIO)
    import CoreGraphics
    import Foundation
    import ImageIO
    import RasterWebP
    import RasterWebPCoreGraphics
    import Testing

    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// Every color value with every alpha value, as straight RGBA. The image is 256 × 256.
    private let everyAlpha: [UInt8] = {
        var pixels: [UInt8] = []
        for alpha in UInt8.min...UInt8.max {
            for color in UInt8.min...UInt8.max {
                pixels += [color, 255 - color, color ^ 0x55, alpha]
            }
        }
        return pixels
    }()

    private func premultiply(_ rgba: [UInt8]) -> [UInt8] {
        rgba.indices.map { index in
            index % 4 == 3 ? rgba[index] : UInt8((Int(rgba[index]) * Int(rgba[index | 3]) + 127) / 255)
        }
    }

    private func makeImage(
        _ bytes: [UInt8],
        width: Int,
        height: Int,
        bitsPerComponent: Int = 8,
        bitsPerPixel: Int = 32,
        bytesPerRow: Int? = nil,
        colorSpace: CGColorSpace = sRGB,
        info: UInt32
    ) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: bitsPerComponent,
                bitsPerPixel: bitsPerPixel,
                bytesPerRow: bytesPerRow ?? width * bitsPerPixel / 8,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    /// Draws an image into premultiplied RGBA in its own color space, as an application would.
    private func draw(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: image.colorSpace ?? sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    private func largestDifference(_ first: [UInt8], _ second: [UInt8]) -> Int {
        first.count == second.count ? zip(first, second).map { abs(Int($0) - Int($1)) }.max() ?? 0 : .max
    }

    @Suite("Decoding to CGImage")
    struct CGImageDecodingTests {
        @Test("An image with alpha has the premultiplied pixels of the file")
        func alpha() throws {
            let file = try WebPEncoder.encodeLossless(everyAlpha, width: 256, height: 256)
            let image = try WebPDecoder.decodeCGImage(file)
            #expect(image.alphaInfo == .premultipliedFirst && image.colorSpace?.name == CGColorSpace.sRGB)
            #expect(try draw(image) == premultiply(everyAlpha))
        }

        @Test("An opaque image is marked as opaque")
        func opaque() throws {
            let pixels = everyAlpha.indices.map { $0 % 4 == 3 ? 255 : everyAlpha[$0] }
            let image = try WebPDecoder.decodeCGImage(
                try WebPEncoder.encodeLossless(pixels, width: 256, height: 256)
            )
            #expect(image.alphaInfo == .noneSkipFirst)
            #expect(try draw(image) == pixels)
        }

        @Test("ImageIO shows the same pixels")
        func imageIO() throws {
            for profile in [nil, displayP3.copyICCData() as Data?] {
                let metadata = WebPMetadata(iccProfile: profile.map { [UInt8]($0) })
                let file = try WebPEncoder.encodeLossless(everyAlpha, width: 256, height: 256, metadata: metadata)
                let source = try #require(CGImageSourceCreateWithData(Data(file) as CFData, nil))
                let expected = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                let image = try WebPDecoder.decodeCGImage(file)
                #expect(image.colorSpace?.name == expected.colorSpace?.name)
                // The two may round a premultiplied color differently.
                #expect(largestDifference(try draw(image), try draw(expected)) <= 1)
            }
        }

        @Test("A profile that is damaged or not for RGB is replaced by sRGB")
        func unusableProfile() throws {
            let gray = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)?.copyICCData() as Data?)
            for profile in [[1, 2, 3], [UInt8](gray)] {
                let metadata = WebPMetadata(iccProfile: profile)
                #expect(metadata.makeColorSpace() == nil)
                let file = try WebPEncoder.encodeLossless([1, 2, 3, 255], width: 1, height: 1, metadata: metadata)
                #expect(try WebPDecoder.decodeCGImage(file).colorSpace?.name == CGColorSpace.sRGB)
            }
        }

        @Test("Errors and limits are reported")
        func errors() throws {
            let file = try WebPEncoder.encodeLossless(everyAlpha, width: 256, height: 256)
            let limitError = #expect(throws: WebPError.self) {
                try WebPDecoder.decodeCGImage(file, limits: WebPDecodingLimits(maximumPixelCount: 256 * 256 - 1))
            }
            #expect(limitError?.kind == .limitExceeded)
            let truncated = #expect(throws: WebPError.self) { try WebPDecoder.decodeCGImage(Array(file.dropLast(20))) }
            #expect(truncated?.kind == .truncated)
            // The container is valid, but the pixels are not.
            var damaged = file
            for index in 25..<60 { damaged[index] = 0xFF }
            #expect(throws: WebPError.self) { try WebPDecoder.decodeCGImage(damaged) }
        }

        @Test("Every pixel format becomes an image", arguments: [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8])
        func formats(_ format: WebPPixelFormat) throws {
            let file = try WebPEncoder.encodeLossless(everyAlpha, width: 256, height: 256)
            for alphaMode in [WebPAlphaMode.straight, .premultiplied] {
                let options = WebPDecodingOptions(pixelFormat: format, alphaMode: alphaMode)
                let image = try WebPDecoder.decode(file, options: options).makeCGImage(colorSpace: displayP3)
                #expect(image.colorSpace == displayP3)

                var expected = alphaMode == .premultiplied ? premultiply(everyAlpha) : everyAlpha
                if format.bytesPerPixel == 3 {
                    expected = expected.indices.map { $0 % 4 == 3 ? 255 : expected[$0] }
                } else if alphaMode == .straight {
                    expected = premultiply(expected)
                }
                // CoreGraphics rounds on its own when it premultiplies.
                #expect(largestDifference(try draw(image), expected) <= 1)
            }
        }

        @Test("Padded rows are kept, and a color space that is not RGB is rejected")
        func layoutAndColorSpace() throws {
            let padded: [UInt8] = [1, 2, 3, 4, 5, 6, 0, 0, 7, 8, 9, 10, 11, 12]
            let image = try WebPImage(pixels: padded, width: 2, height: 2, bytesPerRow: 8, pixelFormat: .bgr8)
            #expect(try draw(image.makeCGImage()) == [3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255, 12, 11, 10, 255])
            #expect(throws: WebPError.self) { try image.makeCGImage(colorSpace: CGColorSpaceCreateDeviceGray()) }
        }
    }

    @Suite("Encoding a CGImage")
    struct CGImageEncodingTests {
        /// Where a format keeps red, green, blue and alpha, or a byte that it ignores.
        static let layouts: [(info: UInt32, offsets: [Int])] = {
            let little = CGBitmapInfo.byteOrder32Little.rawValue
            let big = CGBitmapInfo.byteOrder32Big.rawValue
            func layouts(_ last: CGImageAlphaInfo, _ first: CGImageAlphaInfo) -> [(UInt32, [Int])] {
                [
                    (last.rawValue, [0, 1, 2, 3]), (last.rawValue | big, [0, 1, 2, 3]),
                    (last.rawValue | little, [3, 2, 1, 0]), (first.rawValue, [1, 2, 3, 0]),
                    (first.rawValue | big, [1, 2, 3, 0]), (first.rawValue | little, [2, 1, 0, 3]),
                ]
            }
            return layouts(.last, .first) + layouts(.premultipliedLast, .premultipliedFirst)
                + layouts(.noneSkipLast, .noneSkipFirst)
        }()

        @Test("Every layout with eight bits per component is read exactly", arguments: layouts.indices)
        func layout(index: Int) throws {
            let (info, offsets) = Self.layouts[index]
            let alphaInfo = CGImageAlphaInfo(rawValue: info & CGBitmapInfo.alphaInfoMask.rawValue)
            let isPremultiplied = alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
            let isOpaque = alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast
            let source = isPremultiplied ? premultiply(everyAlpha) : everyAlpha

            // Each row is followed by 12 bytes that are not part of the image.
            var bytes = [UInt8](repeating: 0xEE, count: (256 * 4 + 12) * 256)
            for pixel in 0..<256 * 256 {
                let start = pixel / 256 * (256 * 4 + 12) + pixel % 256 * 4
                for channel in 0..<4 {
                    bytes[start + offsets[channel]] = source[pixel * 4 + channel]
                }
            }
            let image = try makeImage(bytes, width: 256, height: 256, bytesPerRow: 256 * 4 + 12, info: info)
            let decoded = try WebPDecoder.decode(try WebPEncoder.encodeLossless(image)).pixels
            if isPremultiplied {
                // Dividing by alpha and multiplying again gives back every premultiplied value.
                #expect(premultiply(decoded) == source)
            } else if isOpaque {
                #expect(decoded == source.indices.map { $0 % 4 == 3 ? 255 : source[$0] })
            } else {
                #expect(decoded == source)
            }
        }

        @Test("Three-byte pixels and a cropped image are read exactly")
        func threeBytesAndCrop() throws {
            let rgb = (0..<8 * 6 * 3).map { UInt8($0) }
            let image = try makeImage(rgb, width: 8, height: 6, bitsPerPixel: 24, info: CGImageAlphaInfo.none.rawValue)
            let cropped = try #require(image.cropping(to: CGRect(x: 2, y: 3, width: 5, height: 2)))
            var options = WebPDecodingOptions()
            options.pixelFormat = .rgb8
            #expect(try WebPDecoder.decode(try WebPEncoder.encodeLossless(image), options: options).pixels == rgb)
            #expect(
                try WebPDecoder.decode(try WebPEncoder.encodeLossless(cropped), options: options).pixels
                    == Array(rgb[(3 * 8 + 2) * 3..<(3 * 8 + 7) * 3] + rgb[(4 * 8 + 2) * 3..<(4 * 8 + 7) * 3])
            )
        }

        @Test("The color space is stored, unless it is sRGB or a device color space")
        func colorSpaces() throws {
            let pixels: [UInt8] = [10, 20, 30, 255]
            func file(_ colorSpace: CGColorSpace, _ metadata: WebPMetadata = WebPMetadata()) throws -> [UInt8] {
                let info = CGImageAlphaInfo.last.rawValue
                let image = try makeImage(pixels, width: 1, height: 1, colorSpace: colorSpace, info: info)
                return try WebPEncoder.encodeLossless(image, metadata: metadata)
            }
            #expect(try !WebPImageInfo(parsing: file(sRGB)).hasICCProfile)
            #expect(try !WebPImageInfo(parsing: file(CGColorSpaceCreateDeviceRGB())).hasICCProfile)

            let wide = try WebPDecoder.decodeCGImage(file(displayP3))
            #expect(wide.colorSpace?.name == CGColorSpace.displayP3)
            #expect(try draw(wide) == pixels)

            let metadata = WebPMetadata(iccProfile: [9], exif: [1, 2], xmp: [3])
            #expect(try WebPMetadata(parsing: file(displayP3, metadata)) == metadata)
        }

        @Test("A lossy file has the size, alpha and color space of the image")
        func lossy() throws {
            let image = try makeImage(
                premultiply(everyAlpha),
                width: 256,
                height: 256,
                colorSpace: displayP3,
                info: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            let metadata = WebPMetadata(exif: [1, 2])
            let file = try WebPEncoder.encodeLossy(image, metadata: metadata)
            let decoded = try WebPDecoder.decode(file)
            #expect(decoded.width == 256 && decoded.height == 256)
            #expect(everyAlpha.indices.allSatisfy { $0 % 4 != 3 || decoded.pixels[$0] == everyAlpha[$0] })
            let stored = try WebPMetadata(parsing: file)
            #expect(stored.exif == [1, 2] && stored.makeColorSpace()?.name == CGColorSpace.displayP3)
        }

        @Test("Images of other formats are converted")
        func otherFormats() throws {
            func decoded(_ image: CGImage) throws -> [UInt8] {
                try WebPDecoder.decode(try WebPEncoder.encodeLossless(image)).pixels
            }

            // Sixteen bits per component, whose values are multiples of 257, convert exactly.
            let deep = everyAlpha.indices.flatMap { index -> [UInt8] in
                let value = index % 4 == 3 ? 255 : everyAlpha[index]
                return [value, value]
            }
            let deepImage = try makeImage(
                deep,
                width: 256,
                height: 256,
                bitsPerComponent: 16,
                bitsPerPixel: 64,
                info: CGImageAlphaInfo.noneSkipLast.rawValue
            )
            #expect(try decoded(deepImage) == everyAlpha.indices.map { $0 % 4 == 3 ? 255 : everyAlpha[$0] })

            let gray = try makeImage(
                [0, 128, 255],
                width: 3,
                height: 1,
                bitsPerPixel: 8,
                colorSpace: CGColorSpaceCreateDeviceGray(),
                info: CGImageAlphaInfo.none.rawValue
            )
            let grayPixels = try decoded(gray)
            #expect(Array(grayPixels[0..<4]) == [0, 0, 0, 255] && Array(grayPixels[8..<12]) == [255, 255, 255, 255])
            #expect(grayPixels[4] == grayPixels[5] && grayPixels[5] == grayPixels[6])

            let cmyk = try makeImage(
                [0, 0, 0, 0],
                width: 1,
                height: 1,
                colorSpace: CGColorSpaceCreateDeviceCMYK(),
                info: CGImageAlphaInfo.none.rawValue
            )
            #expect(try decoded(cmyk).allSatisfy { $0 >= 250 })

            // An extended color space has no eight-bit form, so its standard one is used.
            let extended = try makeImage(
                [UInt8](repeating: 0, count: 16),
                width: 1,
                height: 1,
                bitsPerComponent: 32,
                bitsPerPixel: 128,
                colorSpace: #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)),
                info: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            )
            let file = try WebPEncoder.encodeLossless(extended)
            #expect(try WebPDecoder.decodeCGImage(file).colorSpace?.name == CGColorSpace.displayP3)
            #expect(try WebPDecoder.decode(file).pixels == [0, 0, 0, 255])
        }

        @Test("An image that is too large is rejected before it is converted")
        func tooLarge() throws {
            let info = CGImageAlphaInfo.last.rawValue
            let image = try makeImage([UInt8](repeating: 0, count: 16384 * 4), width: 16384, height: 1, info: info)
            let error = #expect(throws: WebPError.self) { try WebPEncoder.encodeLossless(image) }
            #expect(error?.kind == .invalidImage)
        }
    }

    @Suite("Encoding an animation from CGImage")
    struct AnimationEncodingTests {
        @Test("ImageIO shows the encoded frames")
        func imageIO() throws {
            // A square moves over a translucent image, so the frames use areas and disposal.
            let info = CGImageAlphaInfo.last.rawValue
            var encoder = try WebPAnimationEncoder(width: 256, height: 256)
            var images: [CGImage] = []
            for step in 0..<4 {
                var pixels = step == 3 ? [UInt8](repeating: 0, count: everyAlpha.count) : everyAlpha
                for row in 40..<80 {
                    for column in 50 * step..<50 * step + 40 {
                        let index = (row * 256 + column) * 4
                        pixels.replaceSubrange(index..<index + 4, with: [200, 100, 50, 255])
                    }
                }
                images.append(try makeImage(pixels, width: 256, height: 256, info: info))
                try encoder.appendLossless(images[step], duration: .milliseconds(100))
            }
            let file = try encoder.finish()

            let source = try #require(CGImageSourceCreateWithData(Data(file) as CFData, nil))
            #expect(CGImageSourceGetCount(source) == 4)
            var decoder = try WebPAnimationDecoder(file)
            for (index, image) in images.enumerated() {
                let shown = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
                #expect(largestDifference(try draw(shown), try draw(image)) <= 1)
                #expect(
                    try decoder.nextFrame()?.image.pixels
                        == WebPDecoder.decode(WebPEncoder.encodeLossless(image)).pixels
                )
            }
        }

        @Test("Lossy frames look like their images")
        func lossyFrames() throws {
            let image = try makeImage(everyAlpha, width: 256, height: 256, info: CGImageAlphaInfo.last.rawValue)
            var encoder = try WebPAnimationEncoder(width: 256, height: 256)
            try encoder.appendLossy(image, duration: .milliseconds(100), options: .init(quality: 90))
            var decoder = try WebPAnimationDecoder(try encoder.finish())
            #expect(
                try decoder.nextFrame()?.image.pixels
                    == WebPDecoder.decode(WebPEncoder.encodeLossy(image, options: .init(quality: 90))).pixels
            )
        }

        @Test("An image of another size is rejected")
        func size() throws {
            var encoder = try WebPAnimationEncoder(width: 256, height: 255)
            let image = try makeImage(everyAlpha, width: 256, height: 256, info: CGImageAlphaInfo.last.rawValue)
            let error = #expect(throws: WebPError.self) { try encoder.appendLossless(image, duration: .zero) }
            #expect(error?.kind == .invalidImage)
            let lossyError = #expect(throws: WebPError.self) { try encoder.appendLossy(image, duration: .zero) }
            #expect(lossyError == error)
        }
    }
#endif
