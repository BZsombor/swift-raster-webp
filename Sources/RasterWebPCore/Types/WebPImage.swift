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
