internal import RasterWebPCore

/// Encodes images as VP8 key frames (RFC 6386), with transparency in an `ALPH` chunk (RFC 9649,
/// section 2.7.1.2).
enum LossyEncoder {
    /// What the encoder does at an effort level.
    struct Configuration {
        /// How many of the modes of a 4x4 block are tried completely.
        let subblockCandidates: Int

        /// Whether levels are chosen for the best balance of distortion and size.
        let optimizesLevels: Bool

        /// How much larger the steps of busy areas are, see ``Segments``.
        let activityWeight: Int

        init(_ effort: WebPEncodingEffort) {
            switch effort.level {
            case .fast:
                subblockCandidates = 1
                optimizesLevels = false
                activityWeight = 38
            case .balanced:
                subblockCandidates = 4
                optimizesLevels = false
                activityWeight = 38
            case .best:
                subblockCandidates = 4
                optimizesLevels = true
                activityWeight = 46
            }
        }
    }

    /// The frame header stores the size of the first partition in 19 bits.
    static var maximumFirstPartitionSize: Int { 1 << 19 - 1 }

    /// Encodes the caller's pixels and returns the complete file.
    ///
    /// - Parameter maximumFirstPartitionSize: Only tests use another limit than the format's.
    static func encode(
        _ pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        metadata: WebPMetadata,
        options: WebPLossyEncodingOptions,
        maximumFirstPartitionSize: Int = Self.maximumFirstPartitionSize
    ) throws(WebPError) -> [UInt8] {
        try ARGBImage.validate(pixels.count, width: width, height: height, bytesPerRow: bytesPerRow, format: format)
        let container = try RIFFWriter(width: width, height: height, metadata: metadata)
        var file = try encode(
            pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: format,
            options: options,
            maximumFirstPartitionSize: maximumFirstPartitionSize,
            opaqueHeader: container.header(hasAlpha: false),
            alphaHeader: container.header(hasAlpha: true, isExtended: true)
        ).bytes
        try container.finish(&file)
        return file
    }

    /// Encodes pixels that were checked as the chunks of an image: `ALPH`, if any pixel is not
    /// opaque, and `VP8 `. They follow one of the headers, depending on whether there is an `ALPH`
    /// chunk.
    static func encode(
        _ pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        options: WebPLossyEncodingOptions,
        maximumFirstPartitionSize: Int = Self.maximumFirstPartitionSize,
        opaqueHeader: [UInt8],
        alphaHeader: [UInt8]
    ) throws(WebPError) -> (bytes: [UInt8], hasAlpha: Bool) {
        let configuration = Configuration(options.effort)
        let quantizer = BaseQuantizer(quality: options.quality)

        var rows = MacroblockRow(width: width, height: height, bytesPerRow: bytesPerRow, format: format)
        let activities = activities(of: &rows, in: pixels, rowCount: (height + 15) / 16)
        let hasAlpha = !rows.isOpaque

        var file = hasAlpha ? alphaHeader : opaqueHeader
        if hasAlpha {
            try appendAlpha(
                of: pixels,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                format: format,
                effort: options.effort,
                to: &file
            )
        }

        let chunkOffset = file.count
        RIFFWriter.beginChunk("VP8 ", in: &file)
        let frameOffset = file.count
        // The modes of a very large image may not fit in the first partition. Then its subblock
        // modes get more expensive until they do. Without them it always fits: 1024x1024
        // macroblocks with the DC mode take about 450,000 bytes.
        for modePrice in [1, 3, 9, nil] {
            let isSimple = modePrice == nil
            let segments =
                isSimple
                ? Segments(quantizer: quantizer, macroblockCount: activities.count)
                : Segments(quantizer: quantizer, activities: activities, weight: configuration.activityWeight)
            let store = encodeMacroblocks(
                &rows,
                of: pixels,
                activities: activities,
                segments: segments,
                configuration: configuration,
                modePrice: modePrice
            )
            let frame = FrameWriter(
                width: width,
                height: height,
                store: store,
                segments: segments,
                skipsEmptyMacroblocks: !isSimple
            )
            if frame.write(to: &file, maximumFirstPartitionSize: maximumFirstPartitionSize) { break }
            file.removeSubrange(frameOffset...)
        }
        RIFFWriter.endChunk(at: chunkOffset, in: &file)
        return (file, hasAlpha)
    }

    /// Reads the image once to find out how busy each macroblock is.
    private static func activities(
        of rows: inout MacroblockRow,
        in pixels: Span<UInt8>,
        rowCount: Int
    ) -> [UInt8] {
        let log2Table = CostModel.log2Table
        var activities: [UInt8] = []
        activities.reserveCapacity(rowCount * rows.columnCount)
        for row in 0..<rowCount {
            rows.load(row, from: pixels, lumaOnly: true)
            log2Table.withElementSpan { log2Table in
                rows.blocks.withElementSpan { blocks in
                    for column in 0..<rows.columnCount {
                        let start = column * MacroblockRow.blocksPerMacroblock
                        let luma = blocks.extracting(start..<(start + 16))
                        activities.append(UInt8(Segments.activity(of: luma, log2Table: log2Table)))
                    }
                }
            }
        }
        return activities
    }

    /// Chooses the modes and levels of the whole image.
    private static func encodeMacroblocks(
        _ rows: inout MacroblockRow,
        of pixels: Span<UInt8>,
        activities: [UInt8],
        segments: Segments,
        configuration: Configuration,
        modePrice: Int?
    ) -> MacroblockStore {
        let columnCount = rows.columnCount
        let quantizers = segments.quantizerIndexes.map { SegmentQuantizer(index: $0) }
        var encoder = MacroblockEncoder(
            columnCount: columnCount,
            effort: .init(
                subblockCandidates: configuration.subblockCandidates,
                optimizesLevels: configuration.optimizesLevels,
                modePrice: modePrice
            )
        )
        var store = MacroblockStore()
        for row in 0..<(activities.count / columnCount) {
            rows.load(row, from: pixels)
            let segmentsOfRow = activities[(row * columnCount)..<((row + 1) * columnCount)].map {
                segments.segmentOfActivity[Int($0)]
            }
            encoder.encode(rows, row: row, segments: segmentsOfRow, quantizers: quantizers, into: &store)
        }
        return store
    }

    /// Appends the alpha channel without loss, as the green channel of a VP8L image.
    private static func appendAlpha(
        of pixels: Span<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        format: WebPPixelFormat,
        effort: WebPEncodingEffort,
        to file: inout [UInt8]
    ) throws(WebPError) {
        let configuration = LosslessEncoder.Configuration(alpha: effort)
        var image = try ARGBImage(pixels, width: width, height: height, bytesPerRow: bytesPerRow, format: format)
        image.keepOnlyAlpha()
        let choice = LosslessEncoder.chooseTransforms(for: &image, configuration: configuration) { image in
            image.reload(pixels, bytesPerRow: bytesPerRow, format: format)
            image.keepOnlyAlpha()
        }.choice

        let chunkOffset = file.count
        RIFFWriter.beginChunk("ALPH", in: &file)
        // Lossless compression without a filter, and no hint about preprocessing.
        file.append(1)
        var writer = BitWriter(appendingTo: consume file)
        LosslessEncoder.write(&image, choice: choice, configuration: configuration, hasHeader: false, to: &writer)
        file = writer.finish()
        RIFFWriter.endChunk(at: chunkOffset, in: &file)
    }
}
