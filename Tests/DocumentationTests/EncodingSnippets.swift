import RasterWebP
import Testing

@Suite("Encoding snippets")
struct EncodingSnippets {
    private let bytes = file
    private let pixels = pixelsOf640x480
    private let profile: [UInt8] = [1, 2, 3]
    private let exif: [UInt8] = [4, 5]

    @Test func encode() throws {
        let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480)  // RGBA by default
        #expect(try WebPDecoder.decode(file).pixels == pixels)
    }

    @Test func encodeInDocumentation() throws {
        let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480)
        #expect(try WebPDecoder.decode(file).pixels == pixels)
    }

    @Test func encodeAgain() throws {
        let image = try WebPDecoder.decode(bytes)
        let file = try WebPEncoder.encodeLossless(image, metadata: WebPMetadata(parsing: bytes))
        #expect(try WebPDecoder.decode(file) == image)
        #expect(try WebPMetadata(parsing: file) == WebPMetadata(parsing: bytes))
    }

    @Test func metadata() throws {
        let file = try WebPEncoder.encodeLossless(
            pixels,
            width: 640,
            height: 480,
            metadata: WebPMetadata(iccProfile: profile, exif: exif),
            options: WebPLosslessEncodingOptions(effort: .best)
        )
        #expect(try WebPMetadata(parsing: file).exif == exif)
    }

    @Test func formatMetadataAndEffort() throws {
        let file = try WebPEncoder.encodeLossless(
            pixels,
            width: 640,
            height: 480,
            pixelFormat: .bgra8,
            metadata: WebPMetadata(iccProfile: profile, exif: exif),
            options: WebPLosslessEncodingOptions(effort: .best)  // .fast, .balanced (default) or .best
        )
        let again = try WebPEncoder.encodeLossless(try WebPDecoder.decode(bytes))
        #expect(!file.isEmpty && !again.isEmpty)
    }

    @Test func lossy() throws {
        let options = WebPLossyEncodingOptions(quality: 80)  // from 0 to 100, 75 by default
        let file = try WebPEncoder.encodeLossy(pixels, width: 640, height: 480, options: options)
        #expect(try WebPImageInfo(parsing: file).compression == .lossy)
    }

    @Test func animation() throws {
        let images = [try WebPImage(pixels: pixels, width: 640, height: 480)]
        var encoder = try WebPAnimationEncoder(width: 640, height: 480)
        for image in images {
            try encoder.appendLossless(image, duration: .milliseconds(40))
        }
        let file = try encoder.finish()
        #expect(try WebPDecoder.decode(file) == images[0])
    }

    @Test func transparentColor() throws {
        let options = WebPLosslessEncodingOptions(preservesTransparentColor: false)
        let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480, options: options)
        #expect(try WebPDecoder.decode(file).pixels == pixels)
    }
}
