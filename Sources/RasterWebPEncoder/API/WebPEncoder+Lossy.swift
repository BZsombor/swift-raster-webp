public import RasterWebPCore

extension WebPEncoder {
    /// Encodes pixels as a lossy WebP file, which is much smaller than a lossless one for photos.
    ///
    /// The decoded image looks similar, but its colors are not exactly the same, and they are
    /// stored at half the resolution. Transparency is exact, except that the color of fully
    /// transparent pixels is not kept. The result is the same on every platform.
    ///
    /// - Parameters:
    ///   - pixels: The pixels in scan-line order, with straight alpha.
    ///   - width: The width of the image, from 1 to 16383 pixels.
    ///   - height: The height of the image, from 1 to 16383 pixels.
    ///   - bytesPerRow: The distance between the starts of consecutive rows in `pixels`.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - metadata: The color profile and metadata to store in the file, unchanged. An empty
    ///     payload is not stored, so the file reads back as if it were `nil`.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the size is invalid, `pixels` cannot hold the image or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossy(
        _ pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        pixelFormat: WebPPixelFormat = .rgba8,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        try LossyEncoder.encode(
            pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: pixelFormat,
            metadata: metadata,
            options: options
        )
    }

    /// Encodes tightly packed pixels as a lossy WebP file, which is much smaller than a lossless
    /// one for photos.
    ///
    /// - Parameters:
    ///   - pixels: The pixels in scan-line order, with straight alpha and no padding between
    ///     rows.
    ///   - width: The width of the image, from 1 to 16383 pixels.
    ///   - height: The height of the image, from 1 to 16383 pixels.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - metadata: The color profile and metadata to store in the file, unchanged. An empty
    ///     payload is not stored, so the file reads back as if it were `nil`.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the size is invalid, `pixels` cannot hold the image or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossy(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        pixelFormat: WebPPixelFormat = .rgba8,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        try pixels.withElementSpan { (span) throws(WebPError) in
            try encodeLossy(
                span,
                width: width,
                height: height,
                bytesPerRow: width &* pixelFormat.bytesPerPixel,
                pixelFormat: pixelFormat,
                metadata: metadata,
                options: options
            )
        }
    }

    /// Encodes an image, such as a decoded one, as a lossy WebP file.
    ///
    /// - Parameters:
    ///   - image: The image to encode. Its alpha must be straight.
    ///   - metadata: The color profile and metadata to store in the file, unchanged. An empty
    ///     payload is not stored, so the file reads back as if it were `nil`.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the image has premultiplied alpha or an invalid size, or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossy(
        _ image: WebPImage,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        guard image.alphaMode == .straight else {
            throw WebPError(.premultipliedImage)
        }
        return try image.pixels.withElementSpan { (span) throws(WebPError) in
            try encodeLossy(
                span,
                width: image.width,
                height: image.height,
                bytesPerRow: image.bytesPerRow,
                pixelFormat: image.pixelFormat,
                metadata: metadata,
                options: options
            )
        }
    }
}
