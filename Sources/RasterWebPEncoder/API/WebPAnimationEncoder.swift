public import RasterWebPCore

/// Encodes an animated WebP file, frame by frame.
///
/// Every frame is an image of the whole canvas. The encoder compares it with the frame before it
/// and stores only the area that changed.
///
/// ```swift
/// var encoder = try WebPAnimationEncoder(width: 640, height: 480)
/// for image in images {
///     try encoder.appendLossless(image, duration: .milliseconds(40))
/// }
/// let file = try encoder.finish()
/// ```
///
/// The file has one frame for every appended one, even if nothing changes. A decoder returns
/// exactly the pixels of a lossless frame, and similar ones for a lossy frame, which is much smaller
/// for photos and video. Both kinds can be mixed. The encoder keeps the encoded frames and one canvas in memory.
///
/// To make files smaller, the encoder may store unchanged pixels as transparent ones. The file
/// then declares that it contains transparency, even if every frame is opaque.
public struct WebPAnimationEncoder: Sendable {
    /// The width of the canvas in pixels.
    public let width: Int

    /// The height of the canvas in pixels.
    public let height: Int

    /// The number of frames appended so far.
    public var frameCount: Int { frames.count }

    /// The longest duration that a frame can store in its 24 bits.
    private static var maximumDuration: Duration { .milliseconds(0xFF_FFFF) }

    private let container: RIFFWriter

    /// The complete `ANMF` chunk of every frame.
    private var frames: [[UInt8]] = []
    private var frameByteCount: UInt64 = 0
    private var hasAlpha = false

    /// The pixels that the frames so far stored last, which start out transparent. A decoder shows
    /// exactly these outside of `inexactArea`.
    private(set) var canvas: [UInt32]

    /// The area that the last frame covers.
    private(set) var lastArea: FrameArea?

    /// The area with every pixel that a decoder shows with loss.
    private(set) var inexactArea: FrameArea?

    /// The time at which the last frame ends, before rounding.
    private var endTime = Duration.zero

    /// Creates an encoder for an animation.
    ///
    /// - Parameters:
    ///   - width: The width of the canvas, from 1 to 16383 pixels.
    ///   - height: The height of the canvas, from 1 to 16383 pixels.
    ///   - loopCount: The number of times the animation plays, up to 65535, where `0` means
    ///     forever.
    ///   - metadata: The color profile and metadata to store in the file, unchanged. An empty
    ///     payload is not stored, so the file reads back as if it were `nil`.
    /// - Throws: A `WebPError` if the size or the loop count is invalid, or the metadata is too
    ///   large for a WebP file.
    public init(
        width: Int,
        height: Int,
        loopCount: Int = 0,
        metadata: WebPMetadata = WebPMetadata()
    ) throws(WebPError) {
        let sizes = 1...WebPEncoder.maximumDimension
        guard sizes.contains(width), sizes.contains(height) else {
            throw WebPError(.invalidImageSize)
        }
        guard (0...0xFFFF).contains(loopCount) else {
            throw WebPError(.invalidLoopCount)
        }
        self.width = width
        self.height = height
        container = try RIFFWriter(width: width, height: height, loopCount: loopCount, metadata: metadata)
        canvas = [UInt32](repeating: 0, count: width &* height)
    }

    /// Appends a frame without loss.
    ///
    /// - Parameters:
    ///   - pixels: The pixels of the whole canvas in scan-line order, with straight alpha.
    ///   - bytesPerRow: The distance between the starts of consecutive rows in `pixels`.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up. Many
    ///     viewers show frames of 10 milliseconds or less for longer.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if `pixels` cannot hold the canvas, the duration is negative or too
    ///   long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossless(
        _ pixels: Span<UInt8>,
        bytesPerRow: Int,
        duration: Duration,
        pixelFormat: WebPPixelFormat = .rgba8,
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) {
        let milliseconds = try self.milliseconds(for: duration)
        func loadFrame() throws(WebPError) -> ARGBImage {
            try ARGBImage(
                pixels,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                format: pixelFormat,
                preservesTransparentColor: options.preservesTransparentColor
            )
        }

        let change = Self.change(from: canvas, to: try loadFrame(), lastArea: lastArea, inexactArea: inexactArea)
        let area = change.difference.area
        // Loading the frame checked that the pixels hold the canvas, so they hold the area too.
        let start = area.y &* bytesPerRow &+ area.x &* pixelFormat.bytesPerPixel
        let frame = try encode(
            pixels.extracting(droppingFirst: start),
            bytesPerRow: bytesPerRow,
            pixelFormat: pixelFormat,
            change: change,
            milliseconds: milliseconds,
            options: options
        )
        try append(
            frame,
            area: area,
            clearsLastArea: change.clearsLastArea,
            duration: duration,
            canvas: try loadFrame().pixels,
            inexactArea: nil
        )
    }

    /// Appends a frame of tightly packed pixels without loss.
    ///
    /// - Parameters:
    ///   - pixels: The pixels of the whole canvas in scan-line order, with straight alpha and no
    ///     padding between rows.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if `pixels` cannot hold the canvas, the duration is negative or too
    ///   long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossless(
        _ pixels: [UInt8],
        duration: Duration,
        pixelFormat: WebPPixelFormat = .rgba8,
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) {
        try pixels.withElementSpan { (span) throws(WebPError) in
            try appendLossless(
                span,
                bytesPerRow: width &* pixelFormat.bytesPerPixel,
                duration: duration,
                pixelFormat: pixelFormat,
                options: options
            )
        }
    }

    /// Appends an image, such as a decoded one, as a frame without loss.
    ///
    /// - Parameters:
    ///   - image: An image of the size of the canvas. Its alpha must be straight.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if the image has premultiplied alpha or another size, the duration
    ///   is negative or too long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossless(
        _ image: WebPImage,
        duration: Duration,
        options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
    ) throws(WebPError) {
        guard image.width == width, image.height == height else {
            throw WebPError(.frameImageSizeMismatch)
        }
        guard image.alphaMode == .straight else {
            throw WebPError(.premultipliedImage)
        }
        try image.pixels.withElementSpan { (span) throws(WebPError) in
            try appendLossless(
                span,
                bytesPerRow: image.bytesPerRow,
                duration: duration,
                pixelFormat: image.pixelFormat,
                options: options
            )
        }
    }

    /// Returns the complete file and starts over, without frames, for another animation with the
    /// same settings.
    ///
    /// - Throws: A `WebPError` if the animation has no frames.
    public mutating func finish() throws(WebPError) -> [UInt8] {
        guard !frames.isEmpty else {
            throw WebPError(.noFrames)
        }
        var file = container.header(hasAlpha: hasAlpha)
        file.reserveCapacity(Int(clamping: container.overheadByteCount &+ frameByteCount))
        for index in frames.indices {
            // Each frame is released as soon as it is copied.
            file += frames[index]
            frames[index] = []
        }
        try container.finish(&file)

        frames = []
        frameByteCount = 0
        hasAlpha = false
        lastArea = nil
        inexactArea = nil
        endTime = .zero
        canvas.withMutableElementSpan { $0.update(repeating: 0) }
        return file
    }
}

extension WebPAnimationEncoder {
    /// An encoded frame: its complete `ANMF` chunk, and whether it stores transparency.
    typealias Frame = (chunk: [UInt8], hasAlpha: Bool)

    /// The whole milliseconds that the next frame stores as its duration.
    func milliseconds(for duration: Duration) throws(WebPError) -> UInt32 {
        guard .zero <= duration, duration <= Self.maximumDuration else {
            throw WebPError(.invalidDuration)
        }
        return UInt32(Self.milliseconds(endTime + duration) - Self.milliseconds(endTime))
    }

    /// Appends an encoded frame, after which `canvas` and `inexactArea` describe the canvas. If the
    /// file gets too large, the encoder stays as it was.
    mutating func append(
        _ frame: consuming Frame,
        area: FrameArea,
        clearsLastArea: Bool,
        duration: Duration,
        canvas: consuming [UInt32],
        inexactArea: FrameArea?
    ) throws(WebPError) {
        let byteCount = UInt64(frame.chunk.count)
        try RIFFWriter.checkSize(container.overheadByteCount &+ frameByteCount &+ byteCount)
        if clearsLastArea {
            frames[frames.count - 1][RIFFWriter.frameFlagsOffset] |= RIFFWriter.disposesToBackground
        }
        frameByteCount += byteCount
        hasAlpha = hasAlpha || frame.hasAlpha
        frames.append(frame.chunk)
        lastArea = area
        endTime += duration
        self.canvas = canvas
        self.inexactArea = inexactArea
    }

    /// What a frame changes, and on which canvas.
    private struct Change {
        let difference: FrameDifference

        /// Whether the area of the last frame becomes transparent before this one is drawn.
        let clearsLastArea: Bool
    }

    /// Compares a frame with the canvas as the last frame left it, and with the area of that frame
    /// cleared, and returns the smaller change.
    private static func change(
        from canvas: [UInt32],
        to frame: consuming ARGBImage,
        lastArea: FrameArea?,
        inexactArea: FrameArea?
    ) -> Change {
        let width = frame.width
        let hasAlpha = frame.hasAlpha
        return frame.pixels.withElementSpan { frame in
            canvas.withElementSpan { canvas in
                func difference(clearing cleared: FrameArea?) -> FrameDifference {
                    FrameDifference(of: frame, from: canvas, width: width, clearing: cleared, inexact: inexactArea)
                }
                let kept = difference(clearing: nil)
                // Clearing only helps where something becomes transparent.
                if hasAlpha, let lastArea {
                    let cleared = difference(clearing: lastArea)
                    if cleared.area.pixelCount < kept.area.pixelCount {
                        return Change(difference: cleared, clearsLastArea: true)
                    }
                }
                return Change(difference: kept, clearsLastArea: false)
            }
        }
    }

    /// Encodes the changed area of a frame, whose pixels start at `pixels`, as an `ANMF` chunk.
    ///
    /// The area is stored in the way that is expected to be smaller: with all its pixels, which
    /// replace the canvas, or blended, with the unchanged pixels transparent.
    private func encode(
        _ pixels: Span<UInt8>,
        bytesPerRow: Int,
        pixelFormat: WebPPixelFormat,
        change: Change,
        milliseconds: UInt32,
        options: WebPLosslessEncodingOptions
    ) throws(WebPError) -> Frame {
        let area = change.difference.area
        let cleared = change.clearsLastArea ? lastArea : nil
        let configuration = LosslessEncoder.Configuration(options.effort)
        var image = try ARGBImage(
            pixels,
            width: area.width,
            height: area.height,
            bytesPerRow: bytesPerRow,
            format: pixelFormat,
            preservesTransparentColor: options.preservesTransparentColor
        )
        func reload(_ image: inout ARGBImage) {
            image.reload(pixels, bytesPerRow: bytesPerRow, format: pixelFormat)
        }
        func clearUnchanged(_ image: inout ARGBImage) {
            canvas.withElementSpan {
                image.clearUnchangedPixels(
                    of: area,
                    on: $0,
                    canvasWidth: width,
                    clearing: cleared,
                    inexact: inexactArea
                )
            }
        }

        var best = LosslessEncoder.chooseTransforms(for: &image, configuration: configuration, reload: reload)
        var blends = false
        if change.difference.canBlend {
            clearUnchanged(&image)
            let blended = LosslessEncoder.chooseTransforms(for: &image, configuration: configuration) { image in
                reload(&image)
                clearUnchanged(&image)
            }
            blends = blended.cost < best.cost
            if blends {
                best = blended
            } else {
                reload(&image)
            }
        }

        let header = RIFFWriter.frameHeader(area, milliseconds: milliseconds, blends: blends)
        return Self.write(&image, choice: best.choice, configuration: configuration, header: header)
    }

    /// Writes a lossless image after the header of its frame.
    static func write(
        _ image: inout ARGBImage,
        choice: TransformChoice,
        configuration: LosslessEncoder.Configuration,
        header: [UInt8]
    ) -> Frame {
        var chunk = header
        RIFFWriter.beginChunk("VP8L", in: &chunk)
        var writer = BitWriter(appendingTo: consume chunk)
        LosslessEncoder.write(&image, choice: choice, configuration: configuration, to: &writer)
        chunk = writer.finish()
        RIFFWriter.endChunk(at: header.count, in: &chunk)
        RIFFWriter.endChunk(at: 0, in: &chunk)
        return (chunk, image.hasAlpha)
    }

    /// Rounds a time to whole milliseconds.
    private static func milliseconds(_ time: Duration) -> Int64 {
        let (seconds, attoseconds) = time.components
        return seconds * 1000 + (attoseconds + 500_000_000_000_000) / 1_000_000_000_000_000
    }
}
