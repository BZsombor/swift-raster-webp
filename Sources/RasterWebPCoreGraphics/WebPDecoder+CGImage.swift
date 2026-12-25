#if canImport(CoreGraphics)
    public import CoreGraphics
    public import RasterWebPCore
    public import RasterWebPDecoder

    extension WebPDecoder {
        /// Decodes a complete WebP file into a `CGImage`.
        ///
        /// The image has the color space of the file's ICC profile, or sRGB if the file has no
        /// valid RGB profile. For an animation, the image is its first frame. An orientation in
        /// the EXIF metadata is not applied.
        ///
        /// - Parameters:
        ///   - bytes: The contents of the file.
        ///   - limits: The resources that decoding may use.
        /// - Returns: The decoded image.
        /// - Throws: A `WebPError` if the file is invalid, unsupported or exceeds the limits.
        public static func decodeCGImage(
            _ bytes: [UInt8],
            limits: WebPDecodingLimits = WebPDecodingLimits()
        ) throws(WebPError) -> CGImage {
            try bytes.withUnsafeBufferPointer { (buffer) throws(WebPError) in
                try unsafe decodeCGImage(buffer.span, limits: limits)
            }
        }

        /// Decodes a complete WebP file into a `CGImage`.
        ///
        /// The image has the color space of the file's ICC profile, or sRGB if the file has no
        /// valid RGB profile. For an animation, the image is its first frame. An orientation in
        /// the EXIF metadata is not applied.
        ///
        /// - Parameters:
        ///   - bytes: The contents of the file.
        ///   - limits: The resources that decoding may use.
        /// - Returns: The decoded image.
        /// - Throws: A `WebPError` if the file is invalid, unsupported or exceeds the limits.
        public static func decodeCGImage(
            _ bytes: Span<UInt8>,
            limits: WebPDecodingLimits = WebPDecodingLimits()
        ) throws(WebPError) -> CGImage {
            let info = try WebPImageInfo(parsing: bytes)
            try limits.validateCanvas(width: info.width, height: info.height)
            let colorSpace = info.hasICCProfile ? try WebPMetadata(parsing: bytes).makeColorSpace() : nil

            // CoreGraphics draws premultiplied BGRA without converting it. An image without
            // transparency is marked as opaque, which is faster to draw.
            let options = WebPDecodingOptions(
                pixelFormat: .bgra8,
                alphaMode: info.hasAlpha ? .premultiplied : .straight,
                limits: limits
            )
            let alphaInfo = info.hasAlpha ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst
            let bytesPerRow = info.width * options.pixelFormat.bytesPerPixel

            // The image takes over this memory, so the pixels are never copied.
            let byteCount = bytesPerRow * info.height
            let storage = UnsafeMutableRawPointer.allocate(
                byteCount: byteCount,
                alignment: MemoryLayout<UInt64>.alignment
            )
            let elements = unsafe storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
            do throws(WebPError) {
                var output = unsafe UnsafeMutableBufferPointer(start: elements, count: byteCount).mutableSpan
                try decode(bytes, into: &output, bytesPerRow: bytesPerRow, options: options)
            } catch {
                unsafe storage.deallocate()
                throw error
            }
            let provider = unsafe CGDataProvider(
                dataInfo: nil,
                data: storage,
                size: byteCount,
                releaseData: { _, data, _ in unsafe data.deallocate() }
            )
            guard let provider else {
                unsafe storage.deallocate()
                throw WebPError(.imageConversionFailed)
            }
            return try CGImage.make(
                width: info.width,
                height: info.height,
                bytesPerPixel: options.pixelFormat.bytesPerPixel,
                bytesPerRow: bytesPerRow,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue).union(.byteOrder32Little),
                provider: provider
            )
        }
    }
#endif
