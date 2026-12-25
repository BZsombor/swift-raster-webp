/// An image whose pixels are held in memory, such as a decoded WebP image.
public struct WebPImage: Hashable, Sendable {
    /// The width of the image in pixels.
    public let width: Int

    /// The height of the image in pixels.
    public let height: Int

    /// The memory layout of ``pixels``.
    public let pixelFormat: WebPPixelFormat

    /// How the color channels of ``pixels`` relate to the alpha channel.
    public let alphaMode: WebPAlphaMode

    /// The number of bytes in each row of ``pixels``.
    public let bytesPerRow: Int

    /// The pixels of the image in scan-line order.
    public let pixels: [UInt8]

    /// Creates an image from pixels in memory, such as a decoded image after changing it.
    ///
    /// - Parameters:
    ///   - pixels: The pixels in scan-line order. The image shares the array's storage.
    ///   - width: The width of the image in pixels.
    ///   - height: The height of the image in pixels.
    ///   - bytesPerRow: The distance between the starts of consecutive rows in `pixels`, or `nil`
    ///     for rows without padding.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - alphaMode: How the color channels relate to the alpha channel.
    /// - Throws: A ``WebPError`` if the size is not positive, or if `pixels` or a row cannot hold
    ///   the image.
    public init(
        pixels: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        pixelFormat: WebPPixelFormat = .rgba8,
        alphaMode: WebPAlphaMode = .straight
    ) throws(WebPError) {
        // A product that overflows is no valid row size, and the validation rejects it.
        let bytesPerRow = bytesPerRow ?? width &* pixelFormat.bytesPerPixel
        try Self.validateLayout(
            byteCount: pixels.count,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixelFormat: pixelFormat
        )
        self.init(
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            alphaMode: alphaMode,
            bytesPerRow: bytesPerRow,
            pixels: pixels
        )
    }

    /// Checks that `byteCount` bytes hold an image of the given size and layout. No input makes
    /// the arithmetic overflow.
    package static func validateLayout(
        byteCount: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        pixelFormat: WebPPixelFormat
    ) throws(WebPError) {
        guard width > 0, height > 0 else {
            throw WebPError(.invalidImageSize)
        }
        let (rowByteCount, rowOverflow) = width.multipliedReportingOverflow(by: pixelFormat.bytesPerPixel)
        guard !rowOverflow, bytesPerRow >= rowByteCount else {
            throw WebPError(.invalidInputBytesPerRow)
        }
        let (precedingRows, overflow) = (height - 1).multipliedReportingOverflow(by: bytesPerRow)
        guard !overflow, precedingRows <= byteCount, rowByteCount <= byteCount - precedingRows else {
            throw WebPError(.pixelBufferTooSmall)
        }
    }

    /// Creates an image from pixels that already have the given layout.
    package init(
        width: Int,
        height: Int,
        pixelFormat: WebPPixelFormat,
        alphaMode: WebPAlphaMode,
        bytesPerRow: Int,
        pixels: [UInt8]
    ) {
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.alphaMode = alphaMode
        self.bytesPerRow = bytesPerRow
        self.pixels = pixels
    }
}
