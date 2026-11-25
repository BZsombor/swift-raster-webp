/// Encodes an image as a VP8L bitstream (RFC 9649, section 3) inside a WebP file.
enum LosslessEncoder {
    /// The size of the green alphabet without a color cache: 256 literals and 24 length codes.
    static var greenAlphabetSize: Int { 256 + 24 }

    /// The size of the distance alphabet.
    static var distanceAlphabetSize: Int { 40 }

    /// Encodes the image and returns the complete file.
    static func encode(_ image: borrowing ARGBImage, options: WebPEncodingOptions) -> [UInt8] {
        var writer = BitWriter(appendingTo: RIFFWriter.losslessHeader)
        writeHeader(image, to: &writer)
        // No transforms follow.
        writer.write(0, count: 1)
        writeEntropyCodedImage(image.pixels, to: &writer)
        return RIFFWriter.finishLossless(writer.finish())
    }

    /// Writes the signature, the size, the alpha hint and the version (RFC 9649, section 3.2).
    private static func writeHeader(_ image: borrowing ARGBImage, to writer: inout BitWriter) {
        writer.write(0x2F, count: 8)
        writer.write(UInt32(image.width - 1), count: 14)
        writer.write(UInt32(image.height - 1), count: 14)
        writer.write(image.hasAlpha ? 1 : 0, count: 1)
        writer.write(0, count: 3)
    }

    /// Writes the pixels as literals with one prefix code group, without a color cache.
    private static func writeEntropyCodedImage(_ pixels: [UInt32], to writer: inout BitWriter) {
        var green = [UInt32](repeating: 0, count: greenAlphabetSize)
        var red = [UInt32](repeating: 0, count: 256)
        var blue = [UInt32](repeating: 0, count: 256)
        var alpha = [UInt32](repeating: 0, count: 256)
        for pixel in pixels {
            green[Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)] &+= 1
            red[Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)] &+= 1
            blue[Int(truncatingIfNeeded: pixel & 0xFF)] &+= 1
            alpha[Int(truncatingIfNeeded: pixel &>> 24)] &+= 1
        }
        let codes = [green, red, blue, alpha, [UInt32](repeating: 0, count: distanceAlphabetSize)].map {
            PrefixCode(counts: $0)
        }

        // No color cache, and no meta prefix codes.
        writer.write(0, count: 1)
        writer.write(0, count: 1)
        for code in codes {
            code.writeDefinition(to: &writer)
        }

        let greenCode = codes[0]
        let redCode = codes[1]
        let blueCode = codes[2]
        let alphaCode = codes[3]
        for pixel in pixels {
            greenCode.write(Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF), to: &writer)
            redCode.write(Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF), to: &writer)
            blueCode.write(Int(truncatingIfNeeded: pixel & 0xFF), to: &writer)
            alphaCode.write(Int(truncatingIfNeeded: pixel &>> 24), to: &writer)
        }
    }
}
