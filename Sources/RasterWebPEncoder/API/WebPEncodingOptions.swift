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

    /// Creates encoding options.
    public init(effort: WebPEncodingEffort = .balanced) {
        self.effort = effort
    }
}
