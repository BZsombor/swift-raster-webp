/// The resources that a decoding operation may use.
public struct WebPDecodingLimits: Hashable, Sendable {
    /// The largest number of pixels that an image may have.
    public var maximumPixelCount: Int

    /// The largest amount of memory, in bytes, that decoding may allocate at a time.
    ///
    /// This includes the pixels that a decoding call returns, but not the file, memory that the
    /// caller provides, or images returned by earlier calls.
    public var maximumMemoryByteCount: Int

    /// The largest number of frames that an animation may have in ``WebPAnimationDecoder``.
    public var maximumFrameCount: Int

    /// The largest number of pixels that the frames of an animation may have together in
    /// ``WebPAnimationDecoder``.
    ///
    /// This bounds the work of decoding an animation. Every call returns the whole canvas,
    /// however small its frame is, so each frame counts for at least 1/16 of the canvas.
    public var maximumAnimationPixelCount: Int

    /// Creates decoding limits.
    ///
    /// The defaults suit applications that open files of their users. A server that decodes
    /// untrusted files can usually set much lower limits.
    ///
    /// - Parameters:
    ///   - maximumPixelCount: The largest number of pixels that an image may have.
    ///   - maximumMemoryByteCount: The largest amount of memory, in bytes, that decoding may
    ///     allocate at a time.
    ///   - maximumFrameCount: The largest number of frames that an animation may have.
    ///   - maximumAnimationPixelCount: The largest number of pixels that the frames of an
    ///     animation may have together.
    public init(
        maximumPixelCount: Int = 256_000_000,
        maximumMemoryByteCount: Int = Int.bitWidth == 64 ? 1 << 31 : 1 << 30,
        maximumFrameCount: Int = 65_536,
        maximumAnimationPixelCount: Int = Int(clamping: UInt64(1) << 32)
    ) {
        self.maximumPixelCount = maximumPixelCount
        self.maximumMemoryByteCount = maximumMemoryByteCount
        self.maximumFrameCount = maximumFrameCount
        self.maximumAnimationPixelCount = maximumAnimationPixelCount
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
