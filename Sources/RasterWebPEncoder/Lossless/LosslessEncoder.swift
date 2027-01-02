/// Encodes an image as a VP8L bitstream (RFC 9649, section 3) inside a WebP file.
enum LosslessEncoder {
    /// The transform types of RFC 9649, section 4.
    private enum TransformType: UInt32 {
        case predictor = 0
        case color = 1
        case subtractGreen = 2
        case colorIndexing = 3
    }

    /// Encodes the image and returns the complete file. The transforms change the image;
    /// `reload` copies the caller's pixels into it again, for an encoder that tries several
    /// transforms.
    static func encode(
        _ image: inout ARGBImage,
        metadata: WebPMetadata,
        options: WebPLosslessEncodingOptions,
        reload: (inout ARGBImage) -> Void
    ) throws(WebPError) -> [UInt8] {
        let container = try RIFFWriter(width: image.width, height: image.height, metadata: metadata)
        let configuration = Configuration(options.effort)
        let choice = chooseTransforms(for: &image, configuration: configuration, reload: reload).choice

        var file = container.header(hasAlpha: image.hasAlpha)
        let chunkOffset = file.count
        RIFFWriter.beginChunk("VP8L", in: &file)
        var writer = BitWriter(appendingTo: file, trailerByteCount: container.trailerByteCount)
        write(&image, choice: choice, configuration: configuration, to: &writer)
        file = writer.finish()
        RIFFWriter.endChunk(at: chunkOffset, in: &file)
        try container.finish(&file)
        return file
    }

    /// Chooses the transforms for an image, which is the same afterwards.
    ///
    /// The cost ranks images of the same size at the same effort: it is an estimate, or the size
    /// of a quick trial when the effort tries every choice.
    static func chooseTransforms(
        for image: inout ARGBImage,
        configuration: Configuration,
        reload: (inout ARGBImage) -> Void
    ) -> (choice: TransformChoice, cost: UInt64) {
        guard configuration.triesTransforms else {
            return image.pixels.withElementSpan {
                Analysis.chooseTransforms(
                    $0,
                    width: image.width,
                    height: image.height,
                    rowStep: configuration.analysisRowStep
                )
            }
        }

        // Each choice is tried with the fastest settings, which rank the choices well enough
        // for a fraction of the time.
        let trial = configuration.hasRedAndBlue ? Configuration(.fast) : Configuration(alpha: .fast)
        var candidates: [TransformChoice] = [
            .spatial(subtractsGreen: false, predicts: false), .spatial(subtractsGreen: false, predicts: true),
        ]
        if configuration.hasRedAndBlue {
            candidates.insert(.spatial(subtractsGreen: true, predicts: false), at: 1)
            candidates.append(.spatial(subtractsGreen: true, predicts: true))
        }
        if let palette = image.pixels.withElementSpan({ Palette($0) }) {
            candidates.append(.palette(palette))
        }
        var best = (choice: candidates[0], cost: UInt64.max)
        for candidate in candidates {
            var counter = BitWriter(counting: ())
            write(&image, choice: candidate, configuration: trial, to: &counter)
            let cost = UInt64(counter.byteCount)
            reload(&image)
            if cost < best.cost {
                best = (candidate, cost)
            }
        }
        return best
    }

    /// Applies the transforms of `choice` and writes the bitstream. The header is left out in an
    /// `ALPH` chunk.
    static func write(
        _ image: inout ARGBImage,
        choice: TransformChoice,
        configuration: Configuration,
        hasHeader: Bool = true,
        to writer: inout BitWriter
    ) {
        if hasHeader {
            writeHeader(image, to: &writer)
        }

        let width = image.width
        let height = image.height
        image.pixels.withMutableElementSpan { pixels in
            var codedWidth = width
            switch choice {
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
                        modes: configuration.predictorModes,
                        modePrice: configuration.predictorModePrice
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

        /// Whether the red and blue channels are used, which subtracting green can make smaller.
        let hasRedAndBlue: Bool

        /// See ``ForwardTransforms/applyPredictor(to:width:height:blockBits:modes:modePrice:)``.
        let predictorModePrice: Int

        /// The size of the color transform's blocks in the same way, or `nil` for no color transform.
        let colorTransformBits: Int?

        /// How the entropy-coded images are parsed and coded.
        let entropy: EntropyCoder.Settings

        /// Whether every choice of transforms is tried, instead of the one that the analysis
        /// estimates to be the smallest.
        let triesTransforms: Bool

        /// The analysis counts every `analysisRowStep`-th row.
        let analysisRowStep: Int

        init(_ effort: WebPEncodingEffort) {
            // Smaller blocks fit the image better and give smaller files, at some cost in speed.
            predictorModePrice = 0
            hasRedAndBlue = true
            switch effort.level {
            case .fast:
                predictorModes = [11, 1, 2, 12]
                predictorBits = 4
                colorTransformBits = nil
                entropy = .init(
                    matches: .init(chainDepth: 8, shallowChainDepth: 1, lazy: false, minimumLength: 4),
                    cacheSizes: [1, 10],
                    groups: nil,
                    optimalParse: nil
                )
                triesTransforms = false
                analysisRowStep = 2
            case .balanced:
                predictorModes = Array(0...13)
                predictorBits = 2
                colorTransformBits = 4
                entropy = .init(
                    matches: .init(chainDepth: 16, shallowChainDepth: 1, lazy: true, minimumLength: 4),
                    cacheSizes: Array(1...10),
                    groups: .init(blockBits: 4, maximumGroups: 64, levels: 3, refines: false),
                    optimalParse: nil
                )
                triesTransforms = false
                analysisRowStep = 1
            case .best:
                predictorModes = Array(0...13)
                predictorBits = 2
                colorTransformBits = 4
                entropy = .init(
                    matches: .init(chainDepth: 16, shallowChainDepth: 1, lazy: true, minimumLength: 6),
                    cacheSizes: Array(1...10),
                    groups: .init(blockBits: 3, maximumGroups: 256, levels: 5, refines: true),
                    optimalParse: .init(iterations: 2, chainDepth: 16, shortCodeCount: 0, longLength: 256)
                )
                triesTransforms = true
                analysisRowStep = 1
            }
        }

        /// The settings for the alpha channel, which an `ALPH` chunk stores as the green channel of
        /// an image without red and blue.
        ///
        /// Its pixels hold a quarter of the data of others, so larger blocks are worth the data
        /// that describes them. It has few different pixels, and copies are most of its file, so
        /// every effort level chooses them by their cost.
        init(alpha effort: WebPEncodingEffort) {
            predictorBits = 4
            predictorModePrice = 6
            hasRedAndBlue = false
            colorTransformBits = nil
            analysisRowStep = 1
            switch effort.level {
            case .fast:
                predictorModes = [11, 1, 2, 12]
                entropy = .init(
                    matches: .init(chainDepth: 2, shallowChainDepth: 1, lazy: false, minimumLength: 4),
                    cacheSizes: [1, 10],
                    groups: .init(blockBits: 5, maximumGroups: 64, levels: 3, refines: false),
                    optimalParse: .init(iterations: 1, chainDepth: 4, shortCodeCount: 16, longLength: 64)
                )
                triesTransforms = false
            case .balanced:
                predictorModes = Array(0...13)
                entropy = .init(
                    matches: .init(chainDepth: 16, shallowChainDepth: 1, lazy: true, minimumLength: 6),
                    cacheSizes: Array(1...10),
                    groups: .init(blockBits: 5, maximumGroups: 64, levels: 3, refines: false),
                    optimalParse: .init(iterations: 1, chainDepth: 4, shortCodeCount: 32, longLength: 128)
                )
                triesTransforms = false
            case .best:
                predictorModes = Array(0...13)
                entropy = .init(
                    matches: .init(chainDepth: 16, shallowChainDepth: 1, lazy: true, minimumLength: 6),
                    cacheSizes: Array(1...10),
                    groups: .init(blockBits: 5, maximumGroups: 256, levels: 5, refines: true),
                    optimalParse: .init(iterations: 2, chainDepth: 16, shortCodeCount: 64, longLength: 512)
                )
                triesTransforms = true
            }
        }
    }
}
