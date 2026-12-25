/// Encodes images as WebP files.
public enum WebPEncoder {
    /// The largest width and height that every WebP decoder accepts.
    ///
    /// VP8L could store 16384, but libwebp's encoder and decoder stop at 16383.
    package static var maximumDimension: Int { 16383 }

    /// Encodes pixels as a lossless WebP file.
    ///
    /// The file decodes to exactly these pixels, including the color of fully transparent ones
    /// unless the options allow changing it. The result is the same on every platform.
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
    public static func encodeLossless(
        _ pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        pixelFormat: WebPPixelFormat = .rgba8,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        var image = try ARGBImage(
            pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: pixelFormat,
            preservesTransparentColor: options.preservesTransparentColor
        )
        return try LosslessEncoder.encode(&image, metadata: metadata, options: options) { image in
            image.reload(pixels, bytesPerRow: bytesPerRow, format: pixelFormat)
        }
    }

    /// Encodes tightly packed pixels as a lossless WebP file.
    ///
    /// The file decodes to exactly these pixels, including the color of fully transparent ones
    /// unless the options allow changing it. The result is the same on every platform.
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
    public static func encodeLossless(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        pixelFormat: WebPPixelFormat = .rgba8,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        try pixels.withElementSpan { (span) throws(WebPError) in
            try encodeLossless(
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

    /// Encodes an image, such as a decoded one, as a lossless WebP file.
    ///
    /// - Parameters:
    ///   - image: The image to encode. Its alpha must be straight.
    ///   - metadata: The color profile and metadata to store in the file, unchanged. An empty
    ///     payload is not stored, so the file reads back as if it were `nil`.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the image has premultiplied alpha or an invalid size, or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossless(
        _ image: WebPImage,
        metadata: WebPMetadata = WebPMetadata(),
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        guard image.alphaMode == .straight else {
            throw WebPError(.premultipliedImage)
        }
        return try image.pixels.withElementSpan { (span) throws(WebPError) in
            try encodeLossless(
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
