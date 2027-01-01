internal import RasterWebPCore

/// Decodes the rows of a VP8L image while its data is still arriving.
///
/// Pixels may refer to any earlier pixel as it was before the inverse transforms, so the decoder
/// keeps the untransformed image next to the final one.
struct LosslessRowDecoder {
    /// The number of rows, from the top, whose pixels are final.
    private(set) var finishedRowCount = 0

    private let bitstream: Range<Int>
    private let width: Int
    private let height: Int
    private let budget: MemoryBudget

    /// The input size from which reading the prefix codes is worth another attempt.
    private var nextAttemptEnd = 0

    /// The decoder after the prefix codes, or `nil` while they have not arrived.
    private var decoder: LosslessDecoder?
    private var layout: EntropyImageLayout
    private var transforms: [InverseTransform] = []

    private var progress = EntropyImage.Progress()
    private var untransformedPixels: [UInt32] = []
    private var colorCache: [UInt32] = []
    /// The color cache before the row that is being decoded.
    private var previousColorCache: [UInt32] = []
    /// The last finished row as the predictor transform left it, which the next row depends on.
    private var predictedRow: [UInt32] = []

    /// Creates a decoder for a bitstream that starts after the 5-byte VP8L header.
    init(bitstream: Range<Int>, width: Int, height: Int, budget: MemoryBudget) throws(WebPError) {
        var budget = budget
        // The untransformed pixels, the predicted row and two color caches of the largest size.
        try budget.reserve(
            count: width * height + width + 2 << LosslessDecoder.maximumColorCacheBits,
            elementSize: MemoryLayout<UInt32>.stride
        )
        self.bitstream = bitstream
        self.width = width
        self.height = height
        self.budget = budget
        layout = EntropyImageLayout(width: width, height: height, colorCacheBits: 0)
    }

    /// Reads everything that precedes the pixels, if it has arrived.
    ///
    /// Every attempt starts from the beginning, so the next one waits until the data has grown by
    /// a quarter. This bounds the work of all attempts, however small the steps of the input are.
    ///
    /// - Returns: Whether the pixels can be decoded.
    mutating func readPrefixCodes(_ input: Span<UInt8>) throws(WebPError) -> Bool {
        guard decoder == nil else {
            return true
        }
        let arrivedEnd = min(bitstream.upperBound, input.count)
        let isComplete = arrivedEnd == bitstream.upperBound
        guard isComplete || arrivedEnd >= nextAttemptEnd else {
            return false
        }
        nextAttemptEnd = arrivedEnd + (arrivedEnd - bitstream.lowerBound) / 4

        var attempt = LosslessDecoder(reader: BitReader(range: bitstream.lowerBound..<arrivedEnd), budget: budget)
        do throws(WebPError) {
            (layout, transforms) = try attempt.readMainImageLayout(input: input, width: width, height: height)
            guard !attempt.reader.isTruncated else {
                throw WebPError(.truncated)
            }
        } catch {
            guard attempt.reader.isTruncated, !isComplete else {
                throw attempt.explained(error)
            }
            return false
        }

        untransformedPixels = [UInt32](repeating: 0, count: layout.width * height)
        colorCache = [UInt32](repeating: 0, count: layout.colorCacheSize)
        previousColorCache = colorCache
        decoder = attempt
        return true
    }

    /// Decodes the rows that have arrived into `pixels`, which holds the whole image.
    ///
    /// It must follow a successful call of ``readPrefixCodes(_:)`` with the same input.
    mutating func decodeRows(_ input: Span<UInt8>, into pixels: inout MutableSpan<UInt32>) throws(WebPError) {
        guard var decoder else {
            return
        }
        // Moving the state into locals lets the closures below use it without overlapping
        // accesses to `self`, and without copying the buffers.
        self.decoder = nil
        var untransformedPixels: [UInt32] = []
        swap(&untransformedPixels, &self.untransformedPixels)
        defer {
            self.decoder = decoder
            swap(&untransformedPixels, &self.untransformedPixels)
        }

        let arrivedEnd = min(bitstream.upperBound, input.count)
        decoder.reader.extend(to: arrivedEnd)
        try untransformedPixels.withMutableElementSpan { (untransformed) throws(WebPError) in
            try decodeEntropyImage(
                input,
                isComplete: arrivedEnd == bitstream.upperBound,
                decoder: &decoder,
                into: &untransformed
            )
            transformFinishedRows(of: untransformed.span, into: &pixels)
        }
    }

    /// Decodes untransformed rows until the image or the data ends.
    private mutating func decodeEntropyImage(
        _ input: Span<UInt8>,
        isComplete: Bool,
        decoder: inout LosslessDecoder,
        into untransformed: inout MutableSpan<UInt32>
    ) throws(WebPError) {
        while progress.row < height {
            let previousReader = decoder.reader
            if !isComplete {
                // Copying the values keeps both buffers, where an assignment would share one.
                for index in colorCache.indices {
                    previousColorCache[index] = colorCache[index]
                }
            }
            do throws(WebPError) {
                try decoder.decodePixels(
                    input: input,
                    pixels: &untransformed,
                    layout: layout,
                    colorCache: &colorCache,
                    progress: &progress,
                    stopsAfterRow: !isComplete
                )
            } catch {
                guard decoder.reader.isTruncated, !isComplete else {
                    throw decoder.explained(error)
                }
                // The row needs data that has not arrived, so decode it again later.
                decoder.reader = previousReader
                swap(&colorCache, &previousColorCache)
                return
            }
        }
    }

    /// Copies the rows that are new since the last call to `pixels` and transforms them there.
    private mutating func transformFinishedRows(
        of untransformed: Span<UInt32>,
        into pixels: inout MutableSpan<UInt32>
    ) {
        let firstRow = finishedRowCount
        let rowCount = progress.row - firstRow
        guard rowCount > 0 else {
            return
        }
        finishedRowCount = progress.row

        let start = firstRow * width
        let source = firstRow * layout.width
        for index in 0..<(rowCount * layout.width) {
            pixels[start + index] = untransformed[source + index]
        }

        for transform in transforms.reversed() {
            guard case .predictor(_, _, let width, _) = transform else {
                transform.apply(to: &pixels, height: rowCount, firstRow: firstRow, at: start)
                continue
            }
            // The predictor needs the row above as it was after the same step. That row takes the
            // place of the final pixels before `start` for as long as the transform runs.
            if firstRow == 0 {
                predictedRow = [UInt32](repeating: 0, count: width)
            } else {
                exchangePredictedRow(with: &pixels, before: start)
            }
            transform.apply(to: &pixels, height: rowCount, firstRow: firstRow, at: start)
            if firstRow > 0 {
                exchangePredictedRow(with: &pixels, before: start)
            }
            let lastRow = start + (rowCount - 1) * width
            for index in 0..<width {
                predictedRow[index] = pixels[lastRow + index]
            }
        }
    }

    private mutating func exchangePredictedRow(with pixels: inout MutableSpan<UInt32>, before end: Int) {
        let start = end - predictedRow.count
        for index in predictedRow.indices {
            let pixel = pixels[start + index]
            pixels[start + index] = predictedRow[index]
            predictedRow[index] = pixel
        }
    }
}
