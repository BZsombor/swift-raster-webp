internal import RasterWebPCore

/// The pixels of an image to encode, as 32-bit values in scan-line order: alpha in the top byte,
/// then red, green and blue, as VP8L stores them (RFC 9649, section 3.1).
///
/// This is the encoder's one working copy of the image. The transforms change it in place.
struct ARGBImage: ~Copyable {
    let width: Int
    let height: Int
    var pixels: [UInt32]

    /// Whether any pixel is not fully opaque.
    var hasAlpha: Bool

    /// Whether the color of fully transparent pixels is set to zero.
    private let clearsTransparentColor: Bool

    /// Copies the caller's pixels after checking that they form a valid image. Unless
    /// `preservesTransparentColor`, fully transparent pixels become 0, the same value for all
    /// of them, which the transforms and the entropy coder handle best.
    init(
        _ source: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        preservesTransparentColor: Bool = true
    ) throws(WebPError) {
        try Self.validate(source.count, width: width, height: height, bytesPerRow: bytesPerRow, format: format)
        self.width = width
        self.height = height

        var pixels = [UInt32](repeating: 0, count: width &* height)
        let opaque = Self.load(
            source,
            into: &pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: format
        )
        self.pixels = pixels
        hasAlpha = opaque != 0xFF
        clearsTransparentColor = hasAlpha && !preservesTransparentColor
        if clearsTransparentColor {
            clearTransparentColor()
        }
    }

    /// Copies the caller's pixels again, after the transforms have changed them. The source
    /// must be the one that the image was made from.
    mutating func reload(_ source: Span<UInt8>, bytesPerRow: Int, format: WebPPixelFormat) {
        let opaque = Self.load(
            source,
            into: &pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: format
        )
        hasAlpha = opaque != 0xFF
        if clearsTransparentColor {
            clearTransparentColor()
        }
    }

    /// Moves alpha to the green channel, where an `ALPH` chunk stores it (RFC 9649,
    /// section 2.7.1.2), and clears the others.
    mutating func keepOnlyAlpha() {
        pixels.withMutableElementSpan { pixels in
            for index in pixels.indices {
                pixels[index] = 0xFF00_0000 | (pixels[index] &>> 16) & 0xFF00
            }
        }
    }

    /// Sets every fully transparent pixel to 0.
    private mutating func clearTransparentColor() {
        pixels.withMutableElementSpan { pixels in
            for index in pixels.indices where pixels[index] < 0x0100_0000 {
                pixels[index] = 0
            }
        }
    }

    /// Converts the caller's pixels and returns the bitwise AND of their alpha values.
    ///
    /// `pixelsPerRow` is the distance between the starts of rows in `pixels`, if it is not `width`.
    static func load(
        _ source: Span<UInt8>,
        into pixels: inout [UInt32],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        pixelsPerRow: Int? = nil
    ) -> UInt32 {
        let pixelsPerRow = pixelsPerRow ?? width
        var opaque: UInt32 = 0xFF
        pixels.withMutableElementSpan { output in
            var row = 0
            while row < height {
                let input = row &* bytesPerRow
                let start = row &* pixelsPerRow
                switch format.layout {
                case .rgba: opaque &= Self.convert(source, input, &output, start, width, red: 0, blue: 2, alpha: 3)
                case .bgra: opaque &= Self.convert(source, input, &output, start, width, red: 2, blue: 0, alpha: 3)
                case .rgb: Self.convert(source, input, &output, start, width, red: 0, blue: 2)
                case .bgr: Self.convert(source, input, &output, start, width, red: 2, blue: 0)
                }
                row &+= 1
            }
        }
        return opaque
    }

    /// Checks the size and the memory layout of an image.
    static func validate(
        _ byteCount: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat
    ) throws(WebPError) {
        guard (1...WebPEncoder.maximumDimension).contains(width), (1...WebPEncoder.maximumDimension).contains(height)
        else {
            throw WebPError(.invalidImageSize)
        }
        try WebPImage.validateLayout(
            byteCount: byteCount,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixelFormat: format
        )
    }

    /// Converts one row of four-byte pixels and returns the bitwise AND of their alpha values.
    @inline(always)
    private static func convert(
        _ source: Span<UInt8>,
        _ input: Int,
        _ output: inout MutableSpan<UInt32>,
        _ start: Int,
        _ width: Int,
        red: Int,
        blue: Int,
        alpha: Int
    ) -> UInt32 {
        var opaque: UInt32 = 0xFF
        var byte = input
        var index = start
        let end = start &+ width
        while index < end {
            let value = UInt32(source[byte &+ alpha])
            opaque &= value
            output[index] =
                value &<< 24 | UInt32(source[byte &+ red]) &<< 16 | UInt32(source[byte &+ 1]) &<< 8
                | UInt32(source[byte &+ blue])
            byte &+= 4
            index &+= 1
        }
        return opaque
    }

    /// Converts one row of three-byte pixels, which are opaque.
    @inline(always)
    private static func convert(
        _ source: Span<UInt8>,
        _ input: Int,
        _ output: inout MutableSpan<UInt32>,
        _ start: Int,
        _ width: Int,
        red: Int,
        blue: Int
    ) {
        var byte = input
        var index = start
        let end = start &+ width
        while index < end {
            output[index] =
                0xFF00_0000 | UInt32(source[byte &+ red]) &<< 16 | UInt32(source[byte &+ 1]) &<< 8
                | UInt32(source[byte &+ blue])
            byte &+= 3
            index &+= 1
        }
    }
}
