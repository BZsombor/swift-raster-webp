/// Settings that control how an image is encoded as a lossy file.
public struct WebPLossyEncodingOptions: Hashable, Sendable {
    /// The quality of the image, from 0 for the smallest file to 100 for the best image.
    ///
    /// The numbers mean about the same as in libwebp, the reference implementation. Values outside
    /// of the range count as the nearest one inside.
    public var quality: Int

    /// How much work the encoder does to make the file smaller.
    public var effort: WebPEncodingEffort

    /// Creates encoding options.
    ///
    /// - Parameters:
    ///   - quality: The quality of the image, from 0 to 100.
    ///   - effort: How much work the encoder does to make the file smaller.
    public init(quality: Int = 75, effort: WebPEncodingEffort = .balanced) {
        self.quality = quality
        self.effort = effort
    }
}
