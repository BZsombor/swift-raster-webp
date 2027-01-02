internal import RasterWebPCore

/// Writes the RIFF container around image bitstreams (RFC 9649, section 2).
///
/// An image without metadata uses the simple format: the RIFF header and the `VP8L` chunk. With
/// metadata or an animation, the extended format adds a `VP8X` chunk first, the `ICCP` chunk
/// before the image data and the `EXIF` and `XMP ` chunks after it (section 2.7).
struct RIFFWriter {
    private let width: Int
    private let height: Int

    /// How often an animation plays, or `nil` for a still image.
    private let loopCount: Int?

    private let iccProfile: [UInt8]?
    private let exif: [UInt8]?
    private let xmp: [UInt8]?

    /// The most bytes that the file has besides its image data.
    let overheadByteCount: UInt64

    /// The most bytes that follow the image data, a byte of padding included.
    let trailerByteCount: Int

    /// Lays out the file of an image or a canvas of the given size. Empty payloads are not stored.
    init(width: Int, height: Int, loopCount: Int? = nil, metadata: WebPMetadata) throws(WebPError) {
        func payload(_ bytes: [UInt8]?) -> [UInt8]? {
            bytes.flatMap { $0.isEmpty ? nil : $0 }
        }
        self.width = width
        self.height = height
        self.loopCount = loopCount
        iccProfile = payload(metadata.iccProfile)
        exif = payload(metadata.exif)
        xmp = payload(metadata.xmp)

        // The RIFF and VP8X headers, the ICC profile, the ANIM chunk or the VP8L chunk header, and
        // the trailer.
        let trailer = 1 &+ Self.chunkByteCount(exif) &+ Self.chunkByteCount(xmp)
        overheadByteCount =
            12 &+ 18 &+ Self.chunkByteCount(iccProfile) &+ (loopCount == nil ? 8 : 14) &+ trailer
        // Fail before encoding when the metadata alone is too large.
        try Self.checkSize(overheadByteCount)
        trailerByteCount = Int(clamping: trailer)
    }

    /// The bytes before the image data. ``finish(_:)`` fills in the size of the file.
    ///
    /// A lossy image with an `ALPH` chunk needs the extended format even without metadata.
    func header(hasAlpha: Bool, isExtended: Bool = false) -> [UInt8] {
        var header = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8)
        guard isExtended || loopCount != nil || iccProfile != nil || exif != nil || xmp != nil else {
            return header
        }

        // The flags, MSB first: two reserved bits, ICC profile, alpha, EXIF, XMP, animation
        // and a reserved bit, then 24 reserved bits.
        var flags: UInt8 = 0
        if iccProfile != nil { flags |= 0x20 }
        if hasAlpha { flags |= 0x10 }
        if exif != nil { flags |= 0x08 }
        if xmp != nil { flags |= 0x04 }
        if loopCount != nil { flags |= 0x02 }
        var chunk: [UInt8] = [flags, 0, 0, 0]
        Self.append(UInt32(width - 1), byteCount: 3, to: &chunk)
        Self.append(UInt32(height - 1), byteCount: 3, to: &chunk)
        Self.appendChunk("VP8X", chunk, to: &header)
        if let iccProfile {
            Self.appendChunk("ICCP", iccProfile, to: &header)
        }
        if let loopCount {
            // The background color, which is only a hint, is transparent.
            var chunk: [UInt8] = [0, 0, 0, 0]
            Self.append(UInt32(loopCount), byteCount: 2, to: &chunk)
            Self.appendChunk("ANIM", chunk, to: &header)
        }
        return header
    }

    /// Completes a file that starts with ``header(hasAlpha:)`` and continues with the image data.
    func finish(_ file: inout [UInt8]) throws(WebPError) {
        try Self.checkSize(UInt64(file.count) &+ Self.chunkByteCount(exif) &+ Self.chunkByteCount(xmp))
        if let exif {
            Self.appendChunk("EXIF", exif, to: &file)
        }
        if let xmp {
            Self.appendChunk("XMP ", xmp, to: &file)
        }
        // checkSize keeps the size within 32 bits.
        Self.store(UInt32(file.count &- 8), in: &file, at: 4)
    }

    /// Appends the header of a chunk whose payload the caller appends next.
    static func beginChunk(_ fourCC: String, in bytes: inout [UInt8]) {
        bytes += Array(fourCC.utf8) + [0, 0, 0, 0]
    }

    /// Fills in the size of the chunk that starts at `offset` and ends with `bytes`, and pads it
    /// to an even size. The padding is not part of the size.
    static func endChunk(at offset: Int, in bytes: inout [UInt8]) {
        // A chunk that does not fit in 32 bits makes the file fail checkSize.
        store(UInt32(truncatingIfNeeded: bytes.count &- offset &- 8), in: &bytes, at: offset &+ 4)
        if (bytes.count &- offset) & 1 == 1 {
            bytes.append(0)
        }
    }

    /// Where the flags of a frame are in its `ANMF` chunk, and the flag that makes its area
    /// transparent before the next frame.
    static var frameFlagsOffset: Int { 23 }
    static var disposesToBackground: UInt8 { 0x01 }

    /// The `ANMF` chunk of a frame up to its bitstream (section 2.7.1.1). ``endFrame(in:)``
    /// completes the chunk.
    static func frameHeader(_ area: FrameArea, milliseconds: UInt32, blends: Bool) -> [UInt8] {
        var bytes: [UInt8] = []
        beginChunk("ANMF", in: &bytes)
        for value in [area.x / 2, area.y / 2, area.width - 1, area.height - 1] {
            append(UInt32(value), byteCount: 3, to: &bytes)
        }
        append(milliseconds, byteCount: 3, to: &bytes)
        bytes.append(blends ? 0 : 0x02)
        beginChunk("VP8L", in: &bytes)
        return bytes
    }

    /// Fills in the sizes of a frame that starts with ``frameHeader(_:milliseconds:blends:)`` and
    /// ends with its bitstream.
    static func endFrame(in bytes: inout [UInt8]) {
        endChunk(at: frameFlagsOffset + 1, in: &bytes)
        endChunk(at: 0, in: &bytes)
    }

    /// Checks that a file of `byteCount` bytes can declare its size in the RIFF header.
    static func checkSize(_ byteCount: UInt64) throws(WebPError) {
        guard byteCount &- 8 <= UInt64(RIFFLimits.maximumRIFFSize) else {
            throw WebPError(.fileTooLarge)
        }
    }

    /// The bytes of a chunk with this payload, its header and padding included, or 0 without
    /// one.
    private static func chunkByteCount(_ payload: [UInt8]?) -> UInt64 {
        guard let payload else { return 0 }
        let count = UInt64(payload.count)
        return 8 &+ count &+ count & 1
    }

    private static func appendChunk(_ fourCC: String, _ payload: [UInt8], to bytes: inout [UInt8]) {
        bytes += Array(fourCC.utf8)
        // The sizes were checked before the first chunk is written.
        append(UInt32(truncatingIfNeeded: payload.count), byteCount: 4, to: &bytes)
        bytes += payload
        if payload.count & 1 == 1 {
            bytes.append(0)
        }
    }

    /// Appends the low `byteCount` bytes of `value`, least significant first.
    private static func append(_ value: UInt32, byteCount: Int, to bytes: inout [UInt8]) {
        for index in 0..<byteCount {
            bytes.append(UInt8(truncatingIfNeeded: value >> (8 * index)))
        }
    }

    private static func store(_ value: UInt32, in bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
}
