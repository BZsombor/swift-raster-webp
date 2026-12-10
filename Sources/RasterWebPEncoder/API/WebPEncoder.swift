/// Encodes images as WebP files.
public enum WebPEncoder {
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
    ///   - format: The memory layout of each pixel.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the size is invalid, `pixels` cannot hold the image or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossless(
        _ pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        options: WebPEncodingOptions = WebPEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        var image = try ARGBImage(
            pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: format,
            preservesTransparentColor: options.preservesTransparentColor
        )
        return try LosslessEncoder.encode(&image, options: options) { image in
            image.reload(pixels, bytesPerRow: bytesPerRow, format: format)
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
    ///   - format: The memory layout of each pixel.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the size is invalid, `pixels` cannot hold the image or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossless(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        format: WebPPixelFormat = .rgba8,
        options: WebPEncodingOptions = WebPEncodingOptions()
    ) throws(WebPError) -> [UInt8] {
        try pixels.withElementSpan { (span) throws(WebPError) in
            try encodeLossless(
                span,
                width: width,
                height: height,
                bytesPerRow: width &* format.bytesPerPixel,
                format: format,
                options: options
            )
        }
    }

    /// Encodes an image, such as a decoded one, as a lossless WebP file.
    ///
    /// - Parameters:
    ///   - image: The image to encode. Its alpha must be straight.
    ///   - options: The options for encoding.
    /// - Returns: The contents of the WebP file.
    /// - Throws: A `WebPError` if the image has premultiplied alpha or an invalid size, or the
    ///   metadata is too large for a WebP file.
    public static func encodeLossless(
        _ image: WebPImage,
        options: WebPEncodingOptions = WebPEncodingOptions()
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
                format: image.pixelFormat,
                options: options
            )
        }
    }
}
