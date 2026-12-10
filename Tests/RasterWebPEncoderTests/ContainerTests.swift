import RasterWebP
import Testing

@testable import RasterWebPEncoder

@Suite("Container and metadata")
struct ContainerTests {
    /// The chunks of a file: their FourCC, payload offset and payload size.
    static func chunks(of file: [UInt8]) -> [(fourCC: String, offset: Int, size: Int)] {
        var chunks: [(String, Int, Int)] = []
        var offset = 12
        while offset + 8 <= file.count {
            let fourCC = String(decoding: file[offset..<offset + 4], as: UTF8.self)
            let size = Self.value(file, at: offset + 4, byteCount: 4)
            chunks.append((fourCC, offset + 8, size))
            offset += 8 + size + size % 2
        }
        return chunks
    }

    static func value(_ bytes: [UInt8], at offset: Int, byteCount: Int) -> Int {
        (0..<byteCount).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
    }

    /// Payloads of odd and even lengths, and none.
    static let payloads: [[UInt8]?] = [nil, [1, 2, 3], Array(0..<200).map { UInt8($0) }]

    @Test("A file without metadata uses the simple format")
    func simpleFormat() throws {
        let file = try WebPEncoder.encodeLossless(TestImage.gradient(width: 5, height: 3), width: 5, height: 3)
        let chunks = Self.chunks(of: file)
        #expect(chunks.map(\.fourCC) == ["VP8L"])
        #expect(Self.value(file, at: 4, byteCount: 4) == file.count - 8)
        #expect(file.count % 2 == 0)
    }

    /// Every combination of the payloads for the ICC profile, EXIF and XMP.
    static let combinations: [WebPMetadata] = payloads.flatMap { icc in
        payloads.flatMap { exif in payloads.map { xmp in WebPMetadata(iccProfile: icc, exif: exif, xmp: xmp) } }
    }

    @Test("Every combination of metadata is stored in order and reads back", arguments: combinations)
    func metadata(_ metadata: WebPMetadata) throws {
        for (width, height, pixels) in [
            (7, 5, TestImage.gradient(width: 7, height: 5)), (6, 4, TestImage.solid(width: 6, height: 4)),
        ] {
            let options = WebPEncodingOptions(metadata: metadata)
            let file = try WebPEncoder.encodeLossless(pixels, width: width, height: height, options: options)

            #expect(try WebPMetadata(parsing: file) == metadata)
            #expect(try WebPDecoder.decode(file).pixels == pixels)
            #expect(Self.value(file, at: 4, byteCount: 4) == file.count - 8)
            #expect(file.count % 2 == 0)

            let info = try WebPImageInfo(parsing: file)
            #expect(info.hasICCProfile == (metadata.iccProfile != nil))
            #expect(info.hasEXIF == (metadata.exif != nil))
            #expect(info.hasXMP == (metadata.xmp != nil))

            let chunks = Self.chunks(of: file)
            var expected = metadata == WebPMetadata() ? [] : ["VP8X"]
            if metadata.iccProfile != nil { expected.append("ICCP") }
            expected.append("VP8L")
            if metadata.exif != nil { expected.append("EXIF") }
            if metadata.xmp != nil { expected.append("XMP ") }
            #expect(chunks.map(\.fourCC) == expected)
            #expect(chunks.last.map { $0.offset + $0.size + $0.size % 2 } == file.count)

            if let vp8x = chunks.first, vp8x.fourCC == "VP8X" {
                #expect(vp8x.size == 10)
                let flags = file[vp8x.offset]
                #expect((flags & 0x20 != 0) == (metadata.iccProfile != nil))
                #expect((flags & 0x10 != 0) == info.hasAlpha)
                #expect((flags & 0x08 != 0) == (metadata.exif != nil))
                #expect((flags & 0x04 != 0) == (metadata.xmp != nil))
                #expect(flags & 0xC3 == 0)
                #expect(file[vp8x.offset + 1..<vp8x.offset + 4].allSatisfy { $0 == 0 })
                #expect(Self.value(file, at: vp8x.offset + 4, byteCount: 3) == width - 1)
                #expect(Self.value(file, at: vp8x.offset + 7, byteCount: 3) == height - 1)
            }
        }
    }

    @Test("The alpha flag follows the pixels")
    func alphaFlag() throws {
        let options = WebPEncodingOptions(metadata: WebPMetadata(exif: [1, 2]))
        let opaque = try WebPEncoder.encodeLossless(
            TestImage.solid(width: 4, height: 4),
            width: 4,
            height: 4,
            options: options
        )
        let transparent = try WebPEncoder.encodeLossless(
            TestImage.gradient(width: 4, height: 4),
            width: 4,
            height: 4,
            options: options
        )
        #expect(opaque[20] & 0x10 == 0)
        #expect(transparent[20] & 0x10 != 0)
    }

    @Test("Empty payloads are not stored")
    func emptyPayloads() throws {
        let options = WebPEncodingOptions(metadata: WebPMetadata(iccProfile: [], exif: [], xmp: []))
        let file = try WebPEncoder.encodeLossless(
            TestImage.gradient(width: 5, height: 3),
            width: 5,
            height: 3,
            options: options
        )
        #expect(Self.chunks(of: file).map(\.fourCC) == ["VP8L"])
        #expect(try WebPMetadata(parsing: file) == WebPMetadata())
    }

    @Test("A file must fit the RIFF size")
    func sizeLimit() throws {
        try RIFFWriter.checkSize(0xFFFF_FFFE)
        #expect(throws: WebPError.self) { try RIFFWriter.checkSize(0xFFFF_FFFF) }
        let error = #expect(throws: WebPError.self) { try RIFFWriter.checkSize(1 << 40) }
        #expect(error?.kind == .invalidImage)
    }

    @Test(
        "Transparent colors are kept unless the options allow changing them",
        arguments: [WebPEncodingEffort.fast, .balanced, .best]
    )
    func transparentColor(effort: WebPEncodingEffort) throws {
        let pixels = TestImage.icon(width: 48, height: 40, seed: 12)
        var options = WebPEncodingOptions(effort: effort)
        let kept = try WebPEncoder.encodeLossless(pixels, width: 48, height: 40, options: options)
        #expect(try WebPDecoder.decode(kept).pixels == pixels)

        options.preservesTransparentColor = false
        let cleared = try WebPEncoder.encodeLossless(pixels, width: 48, height: 40, options: options)
        let decoded = try WebPDecoder.decode(cleared).pixels
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[index + 3] == 0 {
                #expect(decoded[index..<index + 4].allSatisfy { $0 == 0 })
            } else {
                #expect(decoded[index..<index + 4] == pixels[index..<index + 4])
            }
        }
        #expect(cleared.count < kept.count)

        // Opaque images and three-byte formats are not changed.
        let opaque = TestImage.smooth(width: 20, height: 10, seed: 13)
        #expect(
            try WebPEncoder.encodeLossless(opaque, width: 20, height: 10, options: options)
                == WebPEncoder.encodeLossless(
                    opaque,
                    width: 20,
                    height: 10,
                    options: WebPEncodingOptions(effort: effort)
                )
        )
    }
}
