internal import RasterWebPCore

/// Writes the RIFF container around an image bitstream (RFC 9649, section 2).
///
/// An image without metadata uses the simple format: the RIFF header and the `VP8L` chunk. With
/// metadata, the extended format adds a `VP8X` chunk first, the `ICCP` chunk before the image
/// and the `EXIF` and `XMP ` chunks after it (section 2.7).
struct RIFFWriter {
    private let iccProfile: [UInt8]?
    private let exif: [UInt8]?
    private let xmp: [UInt8]?

    /// The bytes before the bitstream: the RIFF header, the chunks that precede the image and
    /// the `VP8L` chunk header, whose sizes ``finish(_:)`` fills in.
    let header: [UInt8]

    /// The most bytes that ``finish(_:)`` appends to the bitstream.
    let trailerByteCount: Int

    /// Lays out the file of an image of the given size. Empty payloads are not stored.
    init(width: Int, height: Int, hasAlpha: Bool, metadata: WebPMetadata) throws(WebPError) {
        func payload(_ bytes: [UInt8]?) -> [UInt8]? {
            bytes.flatMap { $0.isEmpty ? nil : $0 }
        }
        iccProfile = payload(metadata.iccProfile)
        exif = payload(metadata.exif)
        xmp = payload(metadata.xmp)

        // Fail before encoding when the metadata alone is too large: the RIFF and VP8X
        // headers, the chunks, the VP8L chunk header and one byte of padding.
        let trailer = 1 &+ Self.chunkByteCount(exif) &+ Self.chunkByteCount(xmp)
        try Self.checkSize(12 &+ 18 &+ Self.chunkByteCount(iccProfile) &+ 8 &+ trailer)
        trailerByteCount = Int(clamping: trailer)

        var header = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8)
        if iccProfile != nil || exif != nil || xmp != nil {
            // The flags, MSB first: two reserved bits, ICC profile, alpha, EXIF, XMP, animation
            // and a reserved bit, then 24 reserved bits.
            var flags: UInt8 = 0
            if iccProfile != nil { flags |= 0x20 }
            if hasAlpha { flags |= 0x10 }
            if exif != nil { flags |= 0x08 }
            if xmp != nil { flags |= 0x04 }
            var chunk: [UInt8] = [flags, 0, 0, 0]
            Self.append(UInt32(width - 1), byteCount: 3, to: &chunk)
            Self.append(UInt32(height - 1), byteCount: 3, to: &chunk)
            Self.appendChunk("VP8X", chunk, to: &header)
            if let iccProfile {
                Self.appendChunk("ICCP", iccProfile, to: &header)
            }
        }
        header += Array("VP8L".utf8) + [0, 0, 0, 0]
        self.header = header
    }

    /// Completes a file that starts with ``header`` and continues with the bitstream.
    func finish(_ file: consuming [UInt8]) throws(WebPError) -> [UInt8] {
        let payloadSize = file.count &- header.count
        // A chunk's payload is padded to an even size, and the padding is not part of its size.
        let padding = payloadSize & 1
        try Self.checkSize(
            UInt64(file.count) &+ UInt64(padding) &+ Self.chunkByteCount(exif) &+ Self.chunkByteCount(xmp)
        )
        if padding == 1 {
            file.append(0)
        }
        if let exif {
            Self.appendChunk("EXIF", exif, to: &file)
        }
        if let xmp {
            Self.appendChunk("XMP ", xmp, to: &file)
        }
        // checkSize keeps every size within 32 bits.
        Self.store(UInt32(file.count &- 8), in: &file, at: 4)
        Self.store(UInt32(payloadSize), in: &file, at: header.count &- 4)
        return file
    }

    /// Checks that a file of `byteCount` bytes can declare its size in the RIFF header.
    static func checkSize(_ byteCount: UInt64) throws(WebPError) {
        guard byteCount &- 8 <= UInt64(RIFFLimits.maximumRIFFSize) else {
            throw WebPError(.metadataTooLarge)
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
