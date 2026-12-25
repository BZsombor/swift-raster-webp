#if canImport(CoreGraphics)
    internal import CoreGraphics
    internal import RasterWebPCore

    /// The pixels of a `CGImage` as RGBA with straight alpha, and their color space.
    struct StraightImage {
        let image: WebPImage

        /// The color space of the pixels, or `nil` if it is not known.
        private let colorSpace: CGColorSpace?

        /// The ICC profile of the pixels, or `nil` for sRGB and for a device color space, which has none.
        var iccProfile: [UInt8]? {
            guard let colorSpace, colorSpace.name != CGColorSpace.sRGB, let data = colorSpace.copyICCData() else {
                return nil
            }
            return Self.withBytes(of: data) { bytes in
                bytes.indices.map { bytes[$0] }
            }
        }

        init(_ source: CGImage) throws(WebPError) {
            if let pixels = Self.pixels(of: source) {
                image = try WebPImage(pixels: pixels, width: source.width, height: source.height)
                colorSpace = source.colorSpace
            } else {
                (image, colorSpace) = try Self.draw(source)
            }
        }

        /// Draws an image of any format into one with eight bits per component. It keeps the color
        /// space if that is possible, and otherwise uses the smallest common one that holds the colors.
        private static func draw(_ source: CGImage) throws(WebPError) -> (WebPImage, CGColorSpace) {
            var colorSpaces: [CGColorSpace] = []
            if let colorSpace = source.colorSpace, colorSpace.model == .rgb {
                colorSpaces.append(colorSpace)
                if colorSpace.isWideGamutRGB, let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) {
                    colorSpaces.append(displayP3)
                }
            }
            if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
                colorSpaces.append(sRGB)
            }

            for colorSpace in colorSpaces {
                let context = unsafe CGContext(
                    data: nil,
                    width: source.width,
                    height: source.height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                guard let context else {
                    continue
                }
                context.setBlendMode(.copy)
                context.interpolationQuality = .none
                context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))

                if let drawn = context.makeImage(), let pixels = pixels(of: drawn) {
                    return (try WebPImage(pixels: pixels, width: source.width, height: source.height), colorSpace)
                }
            }
            throw WebPError(.imageConversionFailed)
        }

        /// Reads the pixels as RGBA with straight alpha, or returns `nil` if their format must be
        /// converted by drawing.
        private static func pixels(of image: CGImage) -> [UInt8]? {
            guard let layout = PixelLayout(image), let data = image.dataProvider?.data else {
                return nil
            }
            return withBytes(of: data) { bytes in
                layout.convert(bytes, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow)
            }
        }

        private static func withBytes<Result>(of data: CFData, _ body: (Span<UInt8>) -> Result) -> Result {
            withExtendedLifetime(data) {
                let buffer = unsafe UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data))
                return unsafe body(buffer.span)
            }
        }
    }

    /// Where a format with eight bits per component keeps the channels of a pixel.
    private struct PixelLayout {
        private let bytesPerPixel: Int
        private let red: Int
        private let green: Int
        private let blue: Int

        /// The offset of the alpha channel, or `nil` for an opaque image.
        private let alpha: Int?
        private let isPremultiplied: Bool

        /// Returns `nil` for a format whose pixels cannot be read directly.
        init?(_ image: CGImage) {
            let order = image.byteOrderInfo
            guard image.bitsPerComponent == 8, image.colorSpace?.model == .rgb, unsafe image.decode == nil,
                image.pixelFormatInfo == .packed, !image.bitmapInfo.contains(.floatComponents),
                order == .orderDefault || order == .order32Big || order == .order32Little
            else {
                return nil
            }
            let alphaInfo = image.alphaInfo
            isPremultiplied = alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast

            if image.bitsPerPixel == 24, alphaInfo == .none, order == .orderDefault {
                (bytesPerPixel, red, green, blue, alpha) = (3, 0, 1, 2, nil)
                return
            }
            guard image.bitsPerPixel == 32 else {
                return nil
            }
            bytesPerPixel = 4

            // The offsets in big-endian order. Little-endian pixels are reversed.
            let offsets: (red: Int, green: Int, blue: Int, alpha: Int)
            switch alphaInfo {
            case .premultipliedLast, .last, .noneSkipLast: offsets = (0, 1, 2, 3)
            case .premultipliedFirst, .first, .noneSkipFirst: offsets = (1, 2, 3, 0)
            default: return nil
            }
            let flip = order == .order32Little ? 3 : 0
            red = offsets.red ^ flip
            green = offsets.green ^ flip
            blue = offsets.blue ^ flip
            alpha = alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast ? nil : offsets.alpha ^ flip
        }

        /// Returns the pixels as RGBA with straight alpha, or `nil` if `bytes` is too short for them.
        func convert(_ bytes: Span<UInt8>, width: Int, height: Int, bytesPerRow: Int) -> [UInt8]? {
            guard bytesPerRow >= width * bytesPerPixel,
                bytes.count >= (height - 1) * bytesPerRow + width * bytesPerPixel
            else {
                return nil
            }
            var pixels: [UInt8] = []
            pixels.reserveCapacity(width * height * 4)
            for row in 0..<height {
                var position = row * bytesPerRow
                for _ in 0..<width {
                    var color = (bytes[position + red], bytes[position + green], bytes[position + blue])
                    let alpha = alpha.map { bytes[position + $0] } ?? 255
                    if isPremultiplied, alpha < 255 {
                        color = (
                            Self.unpremultiply(color.0, alpha), Self.unpremultiply(color.1, alpha),
                            Self.unpremultiply(color.2, alpha)
                        )
                    }
                    pixels.append(color.0)
                    pixels.append(color.1)
                    pixels.append(color.2)
                    pixels.append(alpha)
                    position += bytesPerPixel
                }
            }
            return pixels
        }

        /// Divides a color by its alpha, rounded to the nearest value.
        private static func unpremultiply(_ color: UInt8, _ alpha: UInt8) -> UInt8 {
            guard alpha > 0 else {
                return 0
            }
            let divisor = UInt32(alpha)
            return UInt8(min(255, (UInt32(color) * 255 + divisor / 2) / divisor))
        }
    }
#endif
