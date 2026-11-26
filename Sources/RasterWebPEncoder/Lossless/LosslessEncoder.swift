/// Encodes an image as a VP8L bitstream (RFC 9649, section 3) inside a WebP file.
enum LosslessEncoder {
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
                let deltas = palette.deltas
                deltas.withElementSpan {
                    EntropyCoder.write(
                        $0,
                        width: deltas.count,
                        isMain: false,
                        settings: configuration.entropy,
                        to: &writer
                    )
                }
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
                    let modeWidth = ForwardTransforms.subsampled(width, bits: configuration.predictorBits)
                    modes.withElementSpan {
                        EntropyCoder.write(
                            $0,
                            width: modeWidth,
                            isMain: false,
                            settings: configuration.entropy,
                            to: &writer
                        )
                    }

                    if let colorBits = configuration.colorTransformBits {
                        let elements = ForwardTransforms.applyColorTransform(
                            to: &pixels,
                            width: width,
                            height: height,
                            blockBits: colorBits
                        )
                        writeTransform(.color, to: &writer)
                        writer.write(UInt32(colorBits &- 2), count: 3)
                        let elementWidth = ForwardTransforms.subsampled(width, bits: colorBits)
                        elements.withElementSpan {
                            EntropyCoder.write(
                                $0,
                                width: elementWidth,
                                isMain: false,
                                settings: configuration.entropy,
                                to: &writer
                            )
                        }
                    }
                }
            }
            // No more transforms follow.
            writer.write(0, count: 1)
            EntropyCoder.write(
                pixels.span.extracting(0..<(codedWidth &* height)),
                width: codedWidth,
                isMain: true,
                settings: configuration.entropy,
                to: &writer
            )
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

        /// How the entropy-coded images are parsed and coded.
        let entropy: EntropyCoder.Settings

        init(_ effort: WebPEncodingEffort) {
            // Smaller blocks fit the image better and give smaller files, at some cost in speed.
            switch effort.level {
            case .fast:
                predictorModes = [11, 1, 2, 12]
                predictorBits = 5
                colorTransformBits = nil
                entropy = .init(
                    matches: .init(chainDepth: 8, lazy: false, minimumLength: 4),
                    maximumCacheBits: 10,
                    groups: nil
                )
            case .balanced:
                predictorModes = Array(0...13)
                predictorBits = 3
                colorTransformBits = 4
                entropy = .init(
                    matches: .init(chainDepth: 16, lazy: true, minimumLength: 4),
                    maximumCacheBits: 10,
                    groups: .init(blockBits: 4, maximumGroups: 64, levels: 3, refines: false)
                )
            case .best:
                predictorModes = Array(0...13)
                predictorBits = 2
                colorTransformBits = 4
                entropy = .init(
                    matches: .init(chainDepth: 16, lazy: true, minimumLength: 6),
                    maximumCacheBits: 10,
                    groups: .init(blockBits: 3, maximumGroups: 256, levels: 5, refines: true)
                )
            }
        }
    }
}
