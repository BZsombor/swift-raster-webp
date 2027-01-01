extension WebPImageInfo {
    /// Reads the properties of a complete WebP file without decoding its pixels.
    ///
    /// - Parameter bytes: The contents of the file.
    /// - Throws: A ``WebPError`` if the data is not a valid WebP file.
    public init(parsing bytes: [UInt8]) throws(WebPError) {
        let parse: (UnsafeBufferPointer<UInt8>) throws(WebPError) -> WebPImageInfo = { buffer throws(WebPError) in
            try unsafe WebPImageInfo(parsing: buffer.span)
        }

        // Swift 6.3 requires this marker here, while Swift 6.4 reports it as unnecessary.
        #if compiler(>=6.4)
            self = try bytes.withUnsafeBufferPointer(parse)
        #else
            self = try unsafe bytes.withUnsafeBufferPointer(parse)
        #endif
    }

    /// Reads the properties of a complete WebP file without decoding its pixels.
    ///
    /// - Parameter bytes: The contents of the file.
    /// - Throws: A ``WebPError`` if the data is not a valid WebP file.
    public init(parsing bytes: Span<UInt8>) throws(WebPError) {
        self = try WebPFileLayout(parsing: bytes).info
    }
}
