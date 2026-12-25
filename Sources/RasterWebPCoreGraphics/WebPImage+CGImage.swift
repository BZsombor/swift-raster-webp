#if canImport(CoreGraphics)
    public import CoreGraphics
    public import RasterWebPCore

    extension WebPImage {
        /// Creates a `CGImage` with the pixels of this image, such as a frame of an animation.
        ///
        /// The pixels are copied once. To decode a still image, `WebPDecoder.decodeCGImage(_:limits:)`
        /// needs no copy. For frames that are drawn, decode with the `.bgra8` pixel format and
        /// premultiplied alpha, which CoreGraphics draws without converting them.
        ///
        /// - Parameter colorSpace: The RGB color space of the pixels, or `nil` for sRGB. For a decoded
        ///   image, use the one that `WebPMetadata.makeColorSpace()` returns for its file.
        /// - Returns: The image.
        /// - Throws: A `WebPError` if the color space is not an RGB color space.
        public func makeCGImage(colorSpace: CGColorSpace? = nil) throws(WebPError) -> CGImage {
            let alphaInfo: CGImageAlphaInfo
            var byteOrder: CGBitmapInfo = []
            var pixels = pixels
            switch pixelFormat {
            case .rgba8:
                alphaInfo = alphaMode == .premultiplied ? .premultipliedLast : .last
            case .bgra8:
                alphaInfo = alphaMode == .premultiplied ? .premultipliedFirst : .first
                byteOrder = .byteOrder32Little
            case .rgb8:
                alphaInfo = .none
            default:
                // CoreGraphics has no format for three bytes in blue, green, red order.
                alphaInfo = .none
                for row in 0..<height {
                    for column in 0..<width {
                        let start = row * bytesPerRow + column * 3
                        pixels.swapAt(start, start + 2)
                    }
                }
            }

            let data = pixels.withUnsafeBufferPointer { buffer in
                unsafe CFDataCreate(nil, buffer.baseAddress, buffer.count)
            }
            guard let data, let provider = CGDataProvider(data: data) else {
                throw WebPError(.imageConversionFailed)
            }
            return try CGImage.make(
                width: width,
                height: height,
                bytesPerPixel: pixelFormat.bytesPerPixel,
                bytesPerRow: bytesPerRow,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue).union(byteOrder),
                provider: provider
            )
        }
    }

    extension WebPMetadata {
        /// Creates the color space that the ICC profile describes.
        ///
        /// - Returns: The color space, or `nil` if there is no profile, or none that CoreGraphics can
        ///   use for RGB pixels. The pixels are then in sRGB.
        public func makeColorSpace() -> CGColorSpace? {
            guard let iccProfile else {
                return nil
            }
            let data = iccProfile.withUnsafeBufferPointer { buffer in
                unsafe CFDataCreate(nil, buffer.baseAddress, buffer.count)
            }
            guard let data, let colorSpace = CGColorSpace(iccData: data), colorSpace.model == .rgb else {
                return nil
            }
            return colorSpace
        }
    }

    extension CGImage {
        /// Creates an image with eight bits per component, in sRGB unless there is a color space.
        static func make(
            width: Int,
            height: Int,
            bytesPerPixel: Int,
            bytesPerRow: Int,
            colorSpace: CGColorSpace?,
            bitmapInfo: CGBitmapInfo,
            provider: CGDataProvider
        ) throws(WebPError) -> CGImage {
            guard let colorSpace = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                let image = unsafe CGImage(
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bitsPerPixel: bytesPerPixel * 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo,
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                )
            else {
                throw WebPError(.imageConversionFailed)
            }
            return image
        }
    }
#endif
