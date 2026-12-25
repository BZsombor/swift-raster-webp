/// The resources that a decoding operation may use.
public struct WebPDecodingLimits: Hashable, Sendable {
    /// The largest number of pixels that an image may have.
    public var maximumPixelCount: Int

    /// The largest amount of memory, in bytes, that decoding may allocate at a time.
    ///
    /// This includes the pixels that a decoding call returns, but not the file, memory that the
    /// caller provides, or images returned by earlier calls.
    public var maximumMemoryByteCount: Int

    /// The largest number of frames that an animation may have.
    public var maximumFrameCount = 65_536

    /// The largest number of pixels that the frames of an animation may have together.
    ///
    /// This bounds the work of decoding an animation. Every call returns the whole canvas,
    /// however small its frame is, so each frame counts for at least 1/16 of the canvas.
    public var maximumAnimationPixelCount = Int(clamping: UInt64(1) << 32)

    /// Creates decoding limits.
    ///
    /// - Parameters:
    ///   - maximumPixelCount: The largest number of pixels that an image may have.
    ///   - maximumMemoryByteCount: The largest amount of memory, in bytes, that decoding may
    ///     allocate at a time.
    public init(
        maximumPixelCount: Int = 256_000_000,
        maximumMemoryByteCount: Int = Int.bitWidth == 64 ? 1 << 31 : 1 << 30
    ) {
        self.maximumPixelCount = maximumPixelCount
        self.maximumMemoryByteCount = maximumMemoryByteCount
    }
}

/// The options for decoding a WebP image.
public struct WebPDecodingOptions: Hashable, Sendable {
    /// The memory layout of the decoded pixels.
    public var pixelFormat: WebPPixelFormat

    /// How the decoded color channels relate to the alpha channel.
    public var alphaMode: WebPAlphaMode

    /// The resources that decoding may use.
    public var limits: WebPDecodingLimits

    /// Creates decoding options.
    ///
    /// - Parameters:
    ///   - pixelFormat: The memory layout of the decoded pixels.
    ///   - alphaMode: How the decoded color channels relate to the alpha channel.
    ///   - limits: The resources that decoding may use.
    public init(
        pixelFormat: WebPPixelFormat = .rgba8,
        alphaMode: WebPAlphaMode = .straight,
        limits: WebPDecodingLimits = WebPDecodingLimits()
    ) {
        self.pixelFormat = pixelFormat
        self.alphaMode = alphaMode
        self.limits = limits
    }
}
