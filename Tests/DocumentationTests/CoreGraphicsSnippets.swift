#if canImport(CoreGraphics) && canImport(SwiftUI)
    import CoreGraphics
    import RasterWebP
    import RasterWebPCoreGraphics
    import SwiftUI
    import Testing

    private func show(_ image: CGImage, for duration: Duration) {}

    private struct WebPView: View {
        let image: CGImage

        var body: some View {
            Image(decorative: image, scale: 1)
        }
    }

    @Suite("CoreGraphics snippets")
    struct CoreGraphicsSnippets {
        private let bytes = file

        @Test func decode() throws {
            let image = try WebPDecoder.decodeCGImage(bytes)
            #expect(try image.width == WebPImageInfo(parsing: bytes).width)
        }

        @Test func decodeAndEncode() throws {
            let image = try WebPDecoder.decodeCGImage(bytes)
            let file = try WebPEncoder.encodeLossless(image)
            #expect(try WebPImageInfo(parsing: file).width == image.width)
        }

        @Test func animation() throws {
            let colorSpace = try WebPMetadata(parsing: bytes).makeColorSpace()
            let options = WebPDecodingOptions(pixelFormat: .bgra8, alphaMode: .premultiplied)
            var decoder = try WebPAnimationDecoder(bytes, options: options)

            while let frame = try decoder.nextFrame() {
                show(try frame.image.makeCGImage(colorSpace: colorSpace), for: frame.duration)
            }
        }
    }
#endif
