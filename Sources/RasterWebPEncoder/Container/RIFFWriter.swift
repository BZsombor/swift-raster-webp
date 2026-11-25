/// Writes the RIFF container around an image bitstream (RFC 9649, section 2).
enum RIFFWriter {
    /// The bytes of the RIFF header and the `VP8L` chunk header, whose sizes ``finishLossless(_:)``
    /// fills in once the bitstream is complete.
    static var losslessHeader: [UInt8] {
        Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8L".utf8) + [0, 0, 0, 0]
    }

    /// Completes a file that starts with ``losslessHeader`` and continues with the bitstream.
    static func finishLossless(_ file: consuming [UInt8]) -> [UInt8] {
        let payloadSize = file.count - losslessHeader.count
        // A chunk's payload is padded to an even size, and the padding is not part of its size.
        if payloadSize % 2 == 1 {
            file.append(0)
        }
        // The largest image is 16383 × 16383 pixels of at most about 33 bits each, so every size
        // fits in 32 bits.
        store(UInt32(file.count - 8), in: &file, at: 4)
        store(UInt32(payloadSize), in: &file, at: 16)
        return file
    }

    private static func store(_ value: UInt32, in bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
}
