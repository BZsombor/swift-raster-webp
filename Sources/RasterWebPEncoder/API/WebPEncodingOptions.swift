/// How much work the encoder does to make a file smaller.
///
/// Every level produces the same file for the same input on every platform.
public struct WebPEncodingEffort: Hashable, Sendable {
    enum Level: Hashable, Sendable {
        case fast
        case balanced
        case best
    }

    let level: Level

    private init(_ level: Level) {
        self.level = level
    }

    /// Encodes quickly, for files that are written often or right away.
    public static var fast: WebPEncodingEffort { WebPEncodingEffort(.fast) }

    /// Balances speed and file size. This is the default.
    public static var balanced: WebPEncodingEffort { WebPEncodingEffort(.balanced) }

    /// Makes the smallest files, at the cost of time.
    public static var best: WebPEncodingEffort { WebPEncodingEffort(.best) }
}

/// Settings that control how an image is encoded.
public struct WebPEncodingOptions: Hashable, Sendable {
    /// How much work the encoder does to make the file smaller.
    public var effort: WebPEncodingEffort

    /// The color profile and metadata to store in the file.
    ///
    /// The file stores each payload unchanged, in the chunk of its kind. An empty payload is
    /// not stored, so the file reads back as if it were `nil`.
    public var metadata: WebPMetadata

    /// Whether the file keeps the color of fully transparent pixels.
    ///
    /// When `true`, the default, the file decodes to exactly the encoded pixels. When `false`,
    /// the encoder may replace the red, green and blue values of pixels whose alpha is 0, which
    /// usually makes the file smaller. Such pixels still decode as fully transparent.
    public var preservesTransparentColor: Bool

    /// Creates encoding options.
    public init(
        effort: WebPEncodingEffort = .balanced,
        metadata: WebPMetadata = WebPMetadata(),
        preservesTransparentColor: Bool = true
    ) {
        self.effort = effort
        self.metadata = metadata
        self.preservesTransparentColor = preservesTransparentColor
    }
}
