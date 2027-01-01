public import RasterWebPCore

/// Decodes the rows of a WebP image while its file is still arriving.
///
/// Call ``update(_:)-([UInt8])`` whenever more of the file is there, always with everything that
/// has arrived so far. The decoder continues where it stopped, so a file that arrives in many
/// parts takes little more time than decoding it at once.
///
/// ```swift
/// var decoder = WebPIncrementalDecoder()
/// var bytes: [UInt8] = []
/// for try await part in download {
///     bytes += part
///     try decoder.update(bytes)
///     if let image = decoder.image() {
///         show(image)
///     }
/// }
/// ```
///
/// WebP stores images from top to bottom, so the image appears in that order. For an animation,
/// the decoder returns its first frame as the animation shows it, once that frame is complete.
///
/// The decoder keeps the decoded pixels, and for a lossless image as much memory again. Both, and
/// one image that ``image()`` returns, count toward the memory limit. It does not keep the file.
public struct WebPIncrementalDecoder: Sendable {
    /// The properties of the file as far as it has arrived, or `nil` before its header is there.
    ///
    /// The size never changes. What follows the image data appears later, such as EXIF metadata
    /// and the other frames of an animation.
    public private(set) var info: WebPImageInfo?

    /// The number of rows, from the top, that have been decoded.
    ///
    /// The image is complete when this is its height.
    public private(set) var decodedRowCount = 0

    private let options: WebPDecodingOptions
    private var file = WebPFileReader()
    private var byteCount = 0
    private var failure: WebPError?

    /// The decoded rows as ARGB pixels. Pixels below them may have any value.
    private var pixels: [UInt32] = []
    private var rowDecoder: RowDecoder?

    /// The decoder of the image data. It is indirect because both cases are large, and copying
    /// them as a part of this type would take much code.
    private indirect enum RowDecoder {
        case lossless(LosslessRowDecoder)
        case lossy(LossyDecoder, YUVRowConverter)
    }

    /// Creates a decoder for one file.
    ///
    /// - Parameter options: The options for decoding.
    public init(options: WebPDecodingOptions = WebPDecodingOptions()) {
        self.options = options
    }

    /// Decodes the rows that have arrived since the last call.
    ///
    /// - Parameter bytes: Everything that has arrived of the file, from its first byte.
    /// - Throws: A `WebPError` if the file is invalid, unsupported or exceeds the limits. After
    ///   such an error, every call throws it again, and ``image()`` still returns the rows decoded
    ///   before. An incomplete file is no error, but fewer bytes than in an earlier call are.
    public mutating func update(_ bytes: [UInt8]) throws(WebPError) {
        try bytes.withElementSpan { (span) throws(WebPError) in
            try update(span)
        }
    }

    /// Decodes the rows that have arrived since the last call.
    ///
    /// - Parameter bytes: Everything that has arrived of the file, from its first byte.
    /// - Throws: A `WebPError` if the file is invalid, unsupported or exceeds the limits. After
    ///   such an error, every call throws it again, and ``image()`` still returns the rows decoded
    ///   before. An incomplete file is no error, but fewer bytes than in an earlier call are.
    public mutating func update(_ bytes: Span<UInt8>) throws(WebPError) {
        if let failure {
            throw failure
        }
        guard bytes.count >= byteCount else {
            throw WebPError(.truncated)
        }
        byteCount = bytes.count

        do throws(WebPError) {
            try file.read(bytes)
            guard let layout = file.layout else {
                return
            }
            if info == nil {
                try options.limits.validateCanvas(width: layout.info.width, height: layout.info.height)
            }
            info = layout.info
            if decodedRowCount < layout.info.height {
                try decode(bytes, layout)
            }
        } catch {
            failure = error
            throw error
        }
    }

    /// Returns the image with the rows that have been decoded.
    ///
    /// The image always has its full size. Rows that are still missing are transparent, or black
    /// in a pixel format without alpha. Every call copies the image, so call it only when the
    /// image is about to be shown.
    ///
    /// - Returns: The image, or `nil` while no row has been decoded.
    public func image() -> WebPImage? {
        guard let info, decodedRowCount > 0 else {
            return nil
        }
        return unsafe WebPDecoder.makeImage(width: info.width, height: info.height, options: options) { storage in
            unsafe WebPDecoder.copyPixels(pixels, count: decodedRowCount * info.width, to: storage)
            unsafe WebPDecoder.convertInPlace(storage, width: info.width, height: info.height, options: options)
        }
    }

    /// Decodes the rows that have arrived, unless the image was complete before.
    private mutating func decode(_ bytes: Span<UInt8>, _ layout: WebPFileLayout) throws(WebPError) {
        let info = layout.info
        var budget = MemoryBudget(limit: options.limits.maximumMemoryByteCount)
        // The decoder's pixels and the image that `image()` returns.
        try budget.reserve(count: info.width * info.height, elementSize: 2 * MemoryLayout<UInt32>.stride)

        // Moving the pixels into a local avoids overlapping accesses to `self` in the closures.
        var pixels: [UInt32] = []
        swap(&pixels, &self.pixels)
        defer {
            swap(&pixels, &self.pixels)
        }

        if var frames = layout.frames {
            // The layout contains a complete first frame. Drawn on a transparent canvas, it is
            // what the animation shows first.
            guard let frame = try frames.next(in: bytes) else {
                return
            }
            pixels = [UInt32](repeating: 0, count: info.width * info.height)
            var compositor = FrameCompositor(canvasWidth: info.width, canvasHeight: info.height)
            try pixels.withMutableElementSpan { (pixels) throws(WebPError) in
                try compositor.draw(frame, from: bytes, on: &pixels, budget: budget)
            }
            decodedRowCount = info.height
            return
        }

        guard let payload = layout.imagePayload else {
            return
        }
        let image = ImageSource(
            width: info.width,
            height: info.height,
            compression: info.compression,
            payload: payload,
            alphaPayload: layout.alphaPayload
        )
        if image.isLossless {
            try decodeLossless(bytes, image, budget: budget, into: &pixels)
        } else {
            try decodeLossy(bytes, image, budget: budget, into: &pixels)
        }
    }

    private mutating func decodeLossless(
        _ bytes: Span<UInt8>,
        _ image: ImageSource,
        budget: MemoryBudget,
        into pixels: inout [UInt32]
    ) throws(WebPError) {
        var decoder: LosslessRowDecoder
        if case .lossless(let started) = rowDecoder {
            decoder = started
        } else {
            decoder = try LosslessRowDecoder(
                bitstream: image.bitstream,
                width: image.width,
                height: image.height,
                budget: budget
            )
        }
        // Without this, the decoder's arrays would be copied when they change.
        rowDecoder = nil
        defer {
            rowDecoder = .lossless(decoder)
            decodedRowCount = decoder.finishedRowCount
        }

        guard try decoder.readPrefixCodes(bytes) else {
            return
        }
        if pixels.isEmpty {
            pixels = [UInt32](repeating: 0, count: image.width * image.height)
        }
        try pixels.withMutableElementSpan { (pixels) throws(WebPError) in
            try decoder.decodeRows(bytes, into: &pixels)
        }
    }

    private mutating func decodeLossy(
        _ bytes: Span<UInt8>,
        _ image: ImageSource,
        budget: MemoryBudget,
        into pixels: inout [UInt32]
    ) throws(WebPError) {
        var decoder: LossyDecoder
        var converter: YUVRowConverter
        if case .lossy(let started, let startedConverter) = rowDecoder {
            (decoder, converter) = (started, startedConverter)
        } else {
            guard bytes.count >= LossyDecoder.requiredEnd(input: bytes, payload: image.bitstream) else {
                return
            }
            var budget = budget
            pixels = [UInt32](repeating: 0, count: image.width * image.height)
            (decoder, converter) = try pixels.withMutableElementSpan { (pixels) throws(WebPError) in
                try WebPDecoder.beginLossyImage(bytes, image, budget: &budget, into: &pixels)
            }
        }
        // Without this, the arrays of both would be copied when they change.
        rowDecoder = nil
        defer {
            rowDecoder = .lossy(decoder, converter)
            decodedRowCount = converter.finishedRowCount
        }

        let hasAlpha = image.alphaPayload != nil
        try pixels.withMutableElementSpan { (pixels) throws(WebPError) in
            try decoder.decodeRows(input: bytes) { luma, u, v, rows in
                converter.convert(luma: luma, u: u, v: v, rows: rows, hasAlpha: hasAlpha, into: &pixels)
            }
        }
    }
}
