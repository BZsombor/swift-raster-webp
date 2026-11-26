/// Encodes an image as a VP8L bitstream (RFC 9649, section 3) inside a WebP file.
enum LosslessEncoder {
    /// The size of the green alphabet without a color cache: 256 literals and 24 length codes.
    static var greenAlphabetSize: Int { 256 + 24 }

    /// The size of the distance alphabet.
    static var distanceAlphabetSize: Int { 40 }

    /// The transform types of RFC 9649, section 4.
    private enum TransformType: UInt32 {
        case predictor = 0
        case color = 1
        case subtractGreen = 2
        case colorIndexing = 3
    }

    /// Encodes the image and returns the complete file. The transforms change the image.
    static func encode(_ image: inout ARGBImage, options: WebPEncodingOptions) -> [UInt8] {
        let configuration = Configuration(options.effort)
        var writer = BitWriter(appendingTo: RIFFWriter.losslessHeader)
        writeHeader(image, to: &writer)

        let width = image.width
        let height = image.height
        image.pixels.withMutableElementSpan { pixels in
            var codedWidth = width
            switch Analysis.chooseTransforms(pixels.span, width: width, height: height) {
            case .palette(let palette):
                writeTransform(.colorIndexing, to: &writer)
                writer.write(UInt32(palette.colors.count &- 1), count: 8)
                palette.deltas.withElementSpan { writeImageData($0, isMain: false, to: &writer) }
                codedWidth = palette.applyIndexing(to: &pixels, width: width, height: height)

            case .spatial(let subtractsGreen, let predicts):
                if subtractsGreen {
                    writeTransform(.subtractGreen, to: &writer)
                    ForwardTransforms.subtractGreen(&pixels)
                }
                if predicts {
                    let modes = ForwardTransforms.applyPredictor(
                        to: &pixels,
                        width: width,
                        height: height,
                        blockBits: configuration.predictorBits,
                        modes: configuration.predictorModes
                    )
                    writeTransform(.predictor, to: &writer)
                    writer.write(UInt32(configuration.predictorBits &- 2), count: 3)
                    modes.withElementSpan { writeImageData($0, isMain: false, to: &writer) }

                    if let colorBits = configuration.colorTransformBits {
                        let elements = ForwardTransforms.applyColorTransform(
                            to: &pixels,
                            width: width,
                            height: height,
                            blockBits: colorBits
                        )
                        writeTransform(.color, to: &writer)
                        writer.write(UInt32(colorBits &- 2), count: 3)
                        elements.withElementSpan { writeImageData($0, isMain: false, to: &writer) }
                    }
                }
            }
            // No more transforms follow.
            writer.write(0, count: 1)
            writeImageData(pixels.span.extracting(0..<(codedWidth &* height)), isMain: true, to: &writer)
        }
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

    /// Announces a transform; its data follows.
    private static func writeTransform(_ type: TransformType, to writer: inout BitWriter) {
        writer.write(1, count: 1)
        writer.write(type.rawValue, count: 2)
    }

    /// Writes an entropy-coded image as literals with one prefix code group and no color cache.
    ///
    /// The main image also says that it has no meta prefix codes; the images that hold the data
    /// of transforms have none by definition (RFC 9649, section 3.7.2).
    private static func writeImageData(_ pixels: Span<UInt32>, isMain: Bool, to writer: inout BitWriter) {
        var green = [UInt32](repeating: 0, count: greenAlphabetSize)
        var red = [UInt32](repeating: 0, count: 256)
        var blue = [UInt32](repeating: 0, count: 256)
        var alpha = [UInt32](repeating: 0, count: 256)
        var index = 0
        while index < pixels.count {
            let pixel = pixels[index]
            green[Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)] &+= 1
            red[Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)] &+= 1
            blue[Int(truncatingIfNeeded: pixel & 0xFF)] &+= 1
            alpha[Int(truncatingIfNeeded: pixel &>> 24)] &+= 1
            index &+= 1
        }
        let codes = [green, red, blue, alpha, [UInt32](repeating: 0, count: distanceAlphabetSize)].map {
            PrefixCode(counts: $0)
        }

        // No color cache.
        writer.write(0, count: 1)
        if isMain {
            // No meta prefix codes.
            writer.write(0, count: 1)
        }
        for code in codes {
            code.writeDefinition(to: &writer)
        }

        let greenCode = codes[0]
        let redCode = codes[1]
        let blueCode = codes[2]
        let alphaCode = codes[3]
        index = 0
        while index < pixels.count {
            let pixel = pixels[index]
            greenCode.write(Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF), to: &writer)
            redCode.write(Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF), to: &writer)
            blueCode.write(Int(truncatingIfNeeded: pixel & 0xFF), to: &writer)
            alphaCode.write(Int(truncatingIfNeeded: pixel &>> 24), to: &writer)
            index &+= 1
        }
    }
}

extension LosslessEncoder {
    /// What the encoder does at an effort level.
    struct Configuration {
        /// The predictor modes that are tried for every block.
        let predictorModes: [UInt32]

        /// The predictor's blocks are `1 << predictorBits` pixels wide and high.
        let predictorBits: Int

        /// The size of the color transform's blocks in the same way, or `nil` for no color transform.
        let colorTransformBits: Int?

        init(_ effort: WebPEncodingEffort) {
            // Smaller blocks fit the image better and give smaller files, at some cost in speed.
            switch effort.level {
            case .fast:
                predictorModes = [11, 1, 2, 12]
                predictorBits = 5
                colorTransformBits = nil
            case .balanced:
                predictorModes = Array(0...13)
                predictorBits = 3
                colorTransformBits = 4
            case .best:
                predictorModes = Array(0...13)
                predictorBits = 2
                colorTransformBits = 4
            }
        }
    }
}
