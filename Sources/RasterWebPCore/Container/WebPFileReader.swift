/// Locates the contents of a WebP file, which may still be arriving.
///
/// Every call of ``read(_:)`` continues with the first chunk that had not arrived before.
package struct WebPFileReader {
    /// The properties and the image data of the file, as far as it has arrived.
    ///
    /// It is `nil` until the header of a still image or the first frame of an animation is there.
    package private(set) var layout: WebPFileLayout?

    private var extendedFile: ExtendedFileReader?

    package init() {}

    /// Reads the chunks that have arrived.
    ///
    /// The image data of a still image may extend past `bytes`.
    ///
    /// - Parameter bytes: The start of the file. A later call must not pass fewer bytes.
    package mutating func read(_ bytes: Span<UInt8>) throws(WebPError) {
        do throws(WebPError) {
            try readChunks(bytes, requiresWholeFile: false)
            if let extendedFile {
                layout = try extendedFile.makeLayout()
            }
        } catch {
            guard error.kind == .truncated else {
                throw error
            }
            // What is missing now may still arrive.
            if let extendedFile {
                layout = try? extendedFile.makeLayout()
            }
        }
    }

    /// Locates the contents of a complete file.
    fileprivate static func layout(of bytes: Span<UInt8>) throws(WebPError) -> WebPFileLayout {
        var reader = WebPFileReader()
        try reader.readChunks(bytes, requiresWholeFile: true)
        if let extendedFile = reader.extendedFile {
            return try extendedFile.makeLayout()
        }
        guard let layout = reader.layout else {
            throw WebPError(.missingImageData)
        }
        return layout
    }

    /// Reads chunks up to the end of the file, or throws a `truncated` error where `bytes` ends.
    private mutating func readChunks(_ bytes: Span<UInt8>, requiresWholeFile: Bool) throws(WebPError) {
        if extendedFile == nil, layout == nil {
            var chunks = try RIFFChunkReader(file: bytes)
            if requiresWholeFile {
                try bytes.requireCount(chunks.end)
            }
            guard let first = try chunks.next(in: bytes) else {
                throw WebPError(.noChunks)
            }

            switch first.fourCC {
            case .vp8, .vp8l:
                layout = WebPFileLayout(header: try BitstreamHeader(chunk: first, bytes: bytes), payload: first.payload)
            case .vp8x:
                extendedFile = ExtendedFileReader(
                    canvas: try ExtendedHeader(chunk: first, bytes: bytes),
                    chunks: chunks
                )
            default:
                throw WebPError(.unexpectedFirstChunk)
            }
        }
        try extendedFile?.read(bytes)
    }
}

extension WebPFileLayout {
    /// Locates the contents of a complete WebP file.
    package init(parsing bytes: Span<UInt8>) throws(WebPError) {
        self = try WebPFileReader.layout(of: bytes)
    }

    /// Describes a file that contains only a `VP8 ` or `VP8L` chunk.
    fileprivate init(header: BitstreamHeader, payload: Range<Int>) {
        let info = WebPImageInfo(
            width: header.width,
            height: header.height,
            compression: header.compression,
            hasAlpha: header.hasAlpha,
            animation: nil,
            hasICCProfile: false,
            hasEXIF: false,
            hasXMP: false
        )
        self.init(info: info, imagePayload: payload)
    }
}

/// Reads the chunks that follow the `VP8X` chunk of a file.
private struct ExtendedFileReader {
    private let canvas: ExtendedHeader
    private var chunks: RIFFChunkReader
    private var metadata = MetadataLocations()

    // The contents of a still image.
    private var alphaPayload: Range<Int>?
    private var image: BitstreamHeader?
    private var imagePayload: Range<Int>?

    // The contents of an animation.
    private let frames: AnimationFrameReader
    private let smallestFrameCost: UInt64
    private var parameters: AnimationParameters?
    private var frameCount = 0
    private var animationPixelCount: UInt64 = 0
    private var compression: WebPCompression?
    private var hasAlpha: Bool

    init(canvas: ExtendedHeader, chunks: RIFFChunkReader) {
        self.canvas = canvas
        self.chunks = chunks
        frames = AnimationFrameReader(chunks: chunks, canvasWidth: canvas.width, canvasHeight: canvas.height)
        smallestFrameCost = area(canvas.width, canvas.height) / 16
        hasAlpha = canvas.declaresAlpha
    }

    /// Reads the remaining chunks.
    ///
    /// - Throws: A `truncated` error at the first chunk that has not arrived. The next call
    ///   continues there.
    mutating func read(_ bytes: Span<UInt8>) throws(WebPError) {
        if canvas.isAnimated {
            while try readChunk(bytes) {}
            return
        }

        while image == nil, try readChunk(bytes) {}
        guard let image else {
            throw WebPError(.missingImageData)
        }
        guard image.width == canvas.width, image.height == canvas.height else {
            throw WebPError(.canvasSizeMismatch)
        }
        // The pixels are already reachable, so damage after them must not reject the image.
        while (try? readChunk(bytes)) == true {}
    }

    /// Reads one chunk, and returns whether there was one.
    private mutating func readChunk(_ bytes: Span<UInt8>) throws(WebPError) -> Bool {
        var remainingChunks = chunks
        guard let chunk = try remainingChunks.next(in: bytes) else {
            return false
        }
        if canvas.isAnimated {
            try recordAnimationChunk(chunk, bytes)
        } else if image == nil {
            try recordStillChunk(chunk, bytes)
        } else {
            metadata.record(chunk)
        }
        // An incomplete chunk has thrown an error before this, so it will be read again.
        chunks = remainingChunks
        return true
    }

    private mutating func recordStillChunk(_ chunk: RIFFChunk, _ bytes: Span<UInt8>) throws(WebPError) {
        switch chunk.fourCC {
        case .vp8, .vp8l:
            image = try BitstreamHeader(chunk: chunk, bytes: bytes)
            imagePayload = chunk.payload
        case .alph:
            // The format allows one ALPH chunk, so later ones are ignored.
            alphaPayload = alphaPayload ?? chunk.payload
        default:
            metadata.record(chunk)
        }
    }

    private mutating func recordAnimationChunk(_ chunk: RIFFChunk, _ bytes: Span<UInt8>) throws(WebPError) {
        switch chunk.fourCC {
        case .anim:
            guard parameters == nil else {
                throw WebPError(.duplicateANIM)
            }
            parameters = try AnimationParameters(chunk: chunk, bytes: bytes)
        case .anmf:
            guard parameters != nil else {
                throw WebPError(.frameBeforeANIM)
            }
            let frame = try AnimationFrame(
                chunk: chunk,
                canvasWidth: canvas.width,
                canvasHeight: canvas.height,
                bytes: bytes
            )
            frameCount += 1
            // A file has fewer than 2^28 frames of at most 2^32 pixels.
            animationPixelCount += max(area(frame.info.width, frame.info.height), smallestFrameCost)
            hasAlpha = hasAlpha || frame.info.hasAlpha
            compression = compression.merged(with: frame.info.compression)
        default:
            metadata.record(chunk)
        }
    }

    /// Describes the chunks that have been read.
    func makeLayout() throws(WebPError) -> WebPFileLayout {
        canvas.isAnimated ? try makeAnimationLayout() : try makeStillLayout()
    }

    private func makeStillLayout() throws(WebPError) -> WebPFileLayout {
        guard let image else {
            throw WebPError(.missingImageData)
        }
        let info = WebPImageInfo(
            width: canvas.width,
            height: canvas.height,
            compression: image.compression,
            hasAlpha: canvas.declaresAlpha || alphaPayload != nil || image.hasAlpha,
            animation: nil,
            hasICCProfile: metadata.iccProfile != nil,
            hasEXIF: metadata.exif != nil,
            hasXMP: metadata.xmp != nil
        )
        // A lossless image carries its own alpha, so an ALPH chunk next to it is ignored.
        let lossyAlpha = image.compression == .lossy ? alphaPayload : nil
        return WebPFileLayout(
            info: info,
            imagePayload: imagePayload,
            alphaPayload: lossyAlpha,
            metadata: metadata
        )
    }

    private func makeAnimationLayout() throws(WebPError) -> WebPFileLayout {
        guard let parameters else {
            throw WebPError(.missingANIM)
        }
        guard let compression else {
            throw WebPError(.missingFrames)
        }

        let info = WebPImageInfo(
            width: canvas.width,
            height: canvas.height,
            compression: compression,
            hasAlpha: hasAlpha,
            animation: WebPAnimationInfo(
                frameCount: frameCount,
                loopCount: parameters.loopCount,
                backgroundColor: parameters.backgroundColor
            ),
            hasICCProfile: metadata.iccProfile != nil,
            hasEXIF: metadata.exif != nil,
            hasXMP: metadata.xmp != nil
        )
        return WebPFileLayout(
            info: info,
            imagePayload: nil,
            metadata: metadata,
            frames: frames,
            animationPixelCount: animationPixelCount
        )
    }
}

/// Returns `width * height` for dimensions from a file, which have at most 24 bits.
func area(_ width: Int, _ height: Int) -> UInt64 {
    UInt64(width) * UInt64(height)
}

extension Optional<WebPCompression> {
    fileprivate func merged(with other: WebPCompression) -> WebPCompression {
        guard let self, self != other else {
            return other
        }
        return .mixed
    }
}

/// The contents of a `VP8X` chunk.
private struct ExtendedHeader {
    let width: Int
    let height: Int
    let declaresAlpha: Bool
    let isAnimated: Bool

    init(chunk: RIFFChunk, bytes: Span<UInt8>) throws(WebPError) {
        guard chunk.payload.count == 10 else {
            throw WebPError(.invalidVP8XSize)
        }

        let start = chunk.payload.lowerBound
        try bytes.requireCount(start + 10)
        let flags = bytes[start]

        width = Int(bytes.littleEndianUInt24(at: start + 4)) + 1
        height = Int(bytes.littleEndianUInt24(at: start + 7)) + 1
        declaresAlpha = flags & 0x10 != 0
        isAnimated = flags & 0x02 != 0

        guard UInt64(width) * UInt64(height) <= UInt64(UInt32.max) else {
            throw WebPError(.canvasTooLarge)
        }
    }
}

/// The contents of an `ANIM` chunk.
private struct AnimationParameters {
    let backgroundColor: WebPBackgroundColor
    let loopCount: Int

    init(chunk: RIFFChunk, bytes: Span<UInt8>) throws(WebPError) {
        guard chunk.payload.count >= 6 else {
            throw WebPError(.animTooShort)
        }

        let start = chunk.payload.lowerBound
        try bytes.requireCount(start + 6)
        backgroundColor = WebPBackgroundColor(
            red: bytes[start + 2],
            green: bytes[start + 1],
            blue: bytes[start],
            alpha: bytes[start + 3]
        )
        loopCount = Int(bytes.littleEndianUInt16(at: start + 4))
    }
}
