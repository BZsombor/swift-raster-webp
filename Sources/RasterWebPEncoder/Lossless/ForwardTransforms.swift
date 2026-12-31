/// The forward transforms of RFC 9649, section 4, which turn pixels into residuals that cost
/// fewer bits. Each one changes the image in place and returns the data that a decoder needs to
/// reverse it.
enum ForwardTransforms {
    /// The number of pixels after which the adaptive cost tables are rebuilt. Rebuilding them
    /// more often makes no measurable difference to the size.
    private static var costUpdatePixels: Int { 4096 }

    /// The size of an image of blocks of `1 << bits` pixels.
    static func subsampled(_ size: Int, bits: Int) -> Int {
        (size &+ (1 &<< bits) &- 1) &>> bits
    }

    // MARK: - Subtract green

    /// Subtracts the green channel from the red and the blue ones (RFC 9649, section 4.3).
    static func subtractGreen(_ pixels: inout MutableSpan<UInt32>) {
        var index = 0
        while index < pixels.count {
            let pixel = pixels[index]
            let green = (pixel &>> 8) & 0xFF
            pixels[index] = Pixel.subtract(pixel, green &<< 16 | green)
            index &+= 1
        }
    }

    // MARK: - Predictor

    /// Chooses a predictor mode for every block, replaces the pixels with their residuals, and
    /// returns the modes as the transform stores them (RFC 9649, section 4.1).
    ///
    /// The modes are chosen first, on the original pixels. The residuals are then computed from
    /// the last pixel to the first, so each prediction still sees the original neighbors.
    ///
    /// - Parameter modePrice: The cost in bits of another mode than the one of the block to the
    ///   left. The mode of the block above costs half as much.
    static func applyPredictor(
        to pixels: inout MutableSpan<UInt32>,
        width: Int,
        height: Int,
        blockBits: Int,
        modes candidates: [UInt32],
        modePrice: Int
    ) -> [UInt32] {
        let columns = subsampled(width, bits: blockBits)
        let rows = subsampled(height, bits: blockBits)
        var modes = [UInt32](repeating: 0xFF00_0000 | candidates[0] &<< 8, count: columns &* rows)
        var histogram = [UInt32](repeating: 0, count: 1024)
        var costs = [UInt32](repeating: 0, count: 1024)
        let table = CostModel.log2Table
        let prior = CostModel.residualPrior
        let price = UInt32(modePrice &<< 8)

        table.withElementSpan { table in
            prior.withElementSpan { prior in
                CostModel.updateCosts(&costs, histogram: histogram, table: table, prior: prior)
                var pixelsSinceUpdate = 0
                var previousMode = candidates[0]
                for blockRow in 0..<rows {
                    // The top row and the left column have fixed predictions.
                    let firstRow = max(blockRow &<< blockBits, 1)
                    let endRow = min((blockRow &+ 1) &<< blockBits, height)
                    guard firstRow < endRow else { continue }
                    for blockColumn in 0..<columns {
                        let index = blockRow &* columns &+ blockColumn
                        let firstColumn = max(blockColumn &<< blockBits, 1)
                        let endColumn = min((blockColumn &+ 1) &<< blockBits, width)
                        guard firstColumn < endColumn else { continue }
                        let block = Block(rows: firstRow..<endRow, columns: firstColumn..<endColumn, width: width)

                        let mode = costs.withElementSpan { costs in
                            // The mode of the block to the left usually fits this block too, and
                            // trying it first lets the other modes stop early.
                            var bestMode = previousMode
                            var bestCost = predictionCost(
                                pixels.span,
                                block,
                                mode: previousMode,
                                costs: costs,
                                limit: .max
                            )
                            for mode in candidates where mode != previousMode {
                                let isAbove = blockRow > 0 && modes[index &- columns] == 0xFF00_0000 | mode &<< 8
                                let modeCost = isAbove ? price &>> 1 : price
                                guard modeCost < bestCost else { continue }
                                let cost =
                                    modeCost
                                    &+ predictionCost(
                                        pixels.span,
                                        block,
                                        mode: mode,
                                        costs: costs,
                                        limit: bestCost &- modeCost
                                    )
                                if cost < bestCost {
                                    bestCost = cost
                                    bestMode = mode
                                }
                            }
                            return bestMode
                        }
                        previousMode = mode
                        modes[index] = 0xFF00_0000 | mode &<< 8
                        accumulateResiduals(pixels.span, block, mode: mode, into: &histogram)

                        pixelsSinceUpdate &+= block.rows.count &* block.columns.count
                        if pixelsSinceUpdate >= costUpdatePixels {
                            pixelsSinceUpdate = 0
                            CostModel.updateCosts(&costs, histogram: histogram, table: table, prior: prior)
                        }
                    }
                }
            }
        }

        modes.withElementSpan { modes in
            subtractPredictions(from: &pixels, width: width, height: height, blockBits: blockBits, modes: modes)
        }
        return modes
    }

    /// The pixels of a block that its predictor mode applies to.
    private struct Block {
        let rows: Range<Int>
        let columns: Range<Int>
        let width: Int
    }

    /// Returns the estimated cost of a block's residuals for a mode, or a value of at least
    /// `limit` as soon as the cost reaches it.
    private static func predictionCost(
        _ pixels: Span<UInt32>,
        _ block: Block,
        mode: UInt32,
        costs: Span<UInt32>,
        limit: UInt32
    ) -> UInt32 {
        // Unchecked access (docs/unsafe-audit.md): a block starts at row and column 1 or later,
        // so every neighbor is in the image, and the top-right neighbor of a row's last pixel
        // is the first pixel of the row. A residual's channels index tables of 256 entries.
        precondition(block.rows.lowerBound >= 1 && block.columns.lowerBound >= 1 && costs.count == 1024)
        precondition(block.rows.upperBound &* block.width <= pixels.count && block.columns.upperBound <= block.width)
        return unsafe pixels.withUnchecked { pixels in
            unsafe costs.withUnchecked { costs in
                switch mode {
                case 0: unsafe cost(pixels, block, costs, limit) { _, _, _, _ in 0xFF00_0000 }
                case 1: unsafe cost(pixels, block, costs, limit) { left, _, _, _ in left }
                case 2: unsafe cost(pixels, block, costs, limit) { _, top, _, _ in top }
                case 3: unsafe cost(pixels, block, costs, limit) { _, _, topRight, _ in topRight }
                case 4: unsafe cost(pixels, block, costs, limit) { _, _, _, topLeft in topLeft }
                case 5:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 5, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 6:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 6, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 7:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 7, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 8:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 8, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 9:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 9, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 10:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 10, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 11:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 11, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                case 12:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 12, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                default:
                    unsafe cost(pixels, block, costs, limit) {
                        Pixel.predict(mode: 13, left: $0, top: $1, topRight: $2, topLeft: $3)
                    }
                }
            }
        }
    }

    /// Sums the costs of a block's residuals, one row at a time, until the sum reaches `limit`.
    ///
    /// Rows are stored one after another, so the top-right neighbor of a row's last pixel is the
    /// first pixel of the row itself, which is the neighbor that the format prescribes.
    @unsafe @inline(always)
    private static func cost(
        _ pixels: UnsafeBufferPointer<UInt32>,
        _ block: Block,
        _ costs: UnsafeBufferPointer<UInt32>,
        _ limit: UInt32,
        _ prediction: (_ left: UInt32, _ top: UInt32, _ topRight: UInt32, _ topLeft: UInt32) -> UInt32
    ) -> UInt32 {
        var total: UInt32 = 0
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let top = index &- block.width
                let residual = unsafe Pixel.subtract(
                    pixels[index],
                    prediction(pixels[index &- 1], pixels[top], pixels[top &+ 1], pixels[top &- 1])
                )
                total &+= unsafe channelCosts(residual, costs)
                index &+= 1
            }
            if total >= limit {
                return total
            }
        }
        return total
    }

    /// The sum of the costs of a residual's four channels, from tables of 256 entries per channel
    /// in the order alpha, red, green and blue.
    @unsafe @inline(always)
    private static func channelCosts(_ residual: UInt32, _ costs: UnsafeBufferPointer<UInt32>) -> UInt32 {
        unsafe costs[Int(truncatingIfNeeded: residual &>> 24)]
            &+ costs[256 &+ Int(truncatingIfNeeded: (residual &>> 16) & 0xFF)]
            &+ costs[512 &+ Int(truncatingIfNeeded: (residual &>> 8) & 0xFF)]
            &+ costs[768 &+ Int(truncatingIfNeeded: residual & 0xFF)]
    }

    /// Adds the residuals of a block for a mode to the histogram of the chosen residuals.
    private static func accumulateResiduals(
        _ pixels: Span<UInt32>,
        _ block: Block,
        mode: UInt32,
        into histogram: inout [UInt32]
    ) {
        // Unchecked access, as in `predictionCost`.
        precondition(block.rows.lowerBound >= 1 && block.columns.lowerBound >= 1 && histogram.count == 1024)
        precondition(block.rows.upperBound &* block.width <= pixels.count && block.columns.upperBound <= block.width)
        histogram.withMutableElementSpan { histogram in
            unsafe histogram.withUnchecked { histogram in
                unsafe pixels.withUnchecked { pixels in
                    switch mode {
                    case 0: unsafe accumulate(pixels, block, histogram) { _, _, _, _ in 0xFF00_0000 }
                    case 1: unsafe accumulate(pixels, block, histogram) { left, _, _, _ in left }
                    case 2: unsafe accumulate(pixels, block, histogram) { _, top, _, _ in top }
                    case 3: unsafe accumulate(pixels, block, histogram) { _, _, topRight, _ in topRight }
                    case 4: unsafe accumulate(pixels, block, histogram) { _, _, _, topLeft in topLeft }
                    case 5:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 5, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 6:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 6, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 7:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 7, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 8:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 8, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 9:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 9, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 10:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 10, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 11:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 11, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    case 12:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 12, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    default:
                        unsafe accumulate(pixels, block, histogram) {
                            Pixel.predict(mode: 13, left: $0, top: $1, topRight: $2, topLeft: $3)
                        }
                    }
                }
            }
        }
    }

    /// Adds the residuals of a block to `histogram`, 256 counts per channel.
    @unsafe @inline(always)
    private static func accumulate(
        _ pixels: UnsafeBufferPointer<UInt32>,
        _ block: Block,
        _ histogram: UnsafeMutableBufferPointer<UInt32>,
        _ prediction: (_ left: UInt32, _ top: UInt32, _ topRight: UInt32, _ topLeft: UInt32) -> UInt32
    ) {
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let top = index &- block.width
                let residual = unsafe Pixel.subtract(
                    pixels[index],
                    prediction(pixels[index &- 1], pixels[top], pixels[top &+ 1], pixels[top &- 1])
                )
                unsafe histogram[Int(truncatingIfNeeded: residual &>> 24)] &+= 1
                unsafe histogram[256 &+ Int(truncatingIfNeeded: (residual &>> 16) & 0xFF)] &+= 1
                unsafe histogram[512 &+ Int(truncatingIfNeeded: (residual &>> 8) & 0xFF)] &+= 1
                unsafe histogram[768 &+ Int(truncatingIfNeeded: residual & 0xFF)] &+= 1
                index &+= 1
            }
        }
    }

    /// Replaces every pixel with its residual, from the last pixel to the first.
    private static func subtractPredictions(
        from pixels: inout MutableSpan<UInt32>,
        width: Int,
        height: Int,
        blockBits: Int,
        modes: Span<UInt32>
    ) {
        let columns = subsampled(width, bits: blockBits)
        // Unchecked access (docs/unsafe-audit.md): the runs lie in rows 1 and later from
        // column 1 on, so every neighbor is in the image.
        precondition(pixels.count == width &* height)
        unsafe pixels.withUnchecked { pixels in
            var row = height &- 1
            while row >= 1 {
                let rowStart = row &* width
                let modeRow = (row &>> blockBits) &* columns
                var end = width
                while end > 1 {
                    let block = (end &- 1) &>> blockBits
                    let start = max(block &<< blockBits, 1)
                    let mode = (modes[modeRow &+ block] &>> 8) & 0xF
                    unsafe subtractPredictions(
                        from: pixels,
                        mode: mode,
                        range: (rowStart &+ start)..<(rowStart &+ end),
                        width: width
                    )
                    end = start
                }
                // The leftmost pixel is predicted from the one above it.
                unsafe pixels[rowStart] = Pixel.subtract(pixels[rowStart], pixels[rowStart &- width])
                row &-= 1
            }
        }

        // The top row is predicted from the left, and its first pixel from opaque black.
        var column = width &- 1
        while column >= 1 {
            pixels[column] = Pixel.subtract(pixels[column], pixels[column &- 1])
            column &-= 1
        }
        pixels[0] = Pixel.subtract(pixels[0], 0xFF00_0000)
    }

    /// Replaces a run of pixels that share a mode with their residuals, from right to left.
    @unsafe
    private static func subtractPredictions(
        from pixels: UnsafeMutableBufferPointer<UInt32>,
        mode: UInt32,
        range: Range<Int>,
        width: Int
    ) {
        switch mode {
        case 0: unsafe residuals(pixels, range, width) { _, _, _, _ in 0xFF00_0000 }
        case 1: unsafe residuals(pixels, range, width) { left, _, _, _ in left }
        case 2: unsafe residuals(pixels, range, width) { _, top, _, _ in top }
        case 3: unsafe residuals(pixels, range, width) { _, _, topRight, _ in topRight }
        case 4: unsafe residuals(pixels, range, width) { _, _, _, topLeft in topLeft }
        case 5:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 5, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 6:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 6, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 7:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 7, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 8:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 8, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 9:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 9, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 10:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 10, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 11:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 11, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        case 12:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 12, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        default:
            unsafe residuals(pixels, range, width) {
                Pixel.predict(mode: 13, left: $0, top: $1, topRight: $2, topLeft: $3)
            }
        }
    }

    @unsafe @inline(always)
    private static func residuals(
        _ pixels: UnsafeMutableBufferPointer<UInt32>,
        _ range: Range<Int>,
        _ width: Int,
        _ prediction: (_ left: UInt32, _ top: UInt32, _ topRight: UInt32, _ topLeft: UInt32) -> UInt32
    ) {
        var index = range.upperBound &- 1
        while index >= range.lowerBound {
            let top = index &- width
            unsafe pixels[index] = Pixel.subtract(
                pixels[index],
                prediction(pixels[index &- 1], pixels[top], pixels[top &+ 1], pixels[top &- 1])
            )
            index &-= 1
        }
    }

    // MARK: - Color transform

    /// The three multipliers of a block of the color transform, in units of 1/32.
    private struct Multipliers: Equatable {
        var greenToRed: Int32 = 0
        var greenToBlue: Int32 = 0
        var redToBlue: Int32 = 0

        /// The transform element: the multipliers as signed bytes in blue, green and red.
        var element: UInt32 {
            0xFF00_0000 | UInt32(UInt8(truncatingIfNeeded: redToBlue)) &<< 16
                | UInt32(UInt8(truncatingIfNeeded: greenToBlue)) &<< 8 | UInt32(UInt8(truncatingIfNeeded: greenToRed))
        }

        init() {}

        init(element: UInt32) {
            greenToRed = Int32(Int8(truncatingIfNeeded: element))
            greenToBlue = Int32(Int8(truncatingIfNeeded: element &>> 8))
            redToBlue = Int32(Int8(truncatingIfNeeded: element &>> 16))
        }
    }

    /// Chooses the multipliers of the color transform for every block, applies them, and
    /// returns the transform's elements (RFC 9649, section 4.2).
    ///
    /// The red and blue channels are predicted from green, and blue also from red, by a least
    /// squares fit of each block. The fit and its neighbors are then compared with adaptive
    /// costs, as are the multipliers of the blocks to the left and above, which cost less to store.
    static func applyColorTransform(
        to pixels: inout MutableSpan<UInt32>,
        width: Int,
        height: Int,
        blockBits: Int
    ) -> [UInt32] {
        let columns = subsampled(width, bits: blockBits)
        let rows = subsampled(height, bits: blockBits)
        var elements = [UInt32](repeating: Multipliers().element, count: columns &* rows)
        // The histograms and costs of red, then blue.
        var histogram = [UInt32](repeating: 0, count: 512)
        var costs = [UInt32](repeating: 0, count: 512)
        let table = CostModel.log2Table
        let prior = CostModel.residualPrior

        table.withElementSpan { table in
            prior.withElementSpan { prior in
                CostModel.updateCosts(&costs, histogram: histogram, table: table, prior: prior)
                var pixelsSinceUpdate = 0
                for blockRow in 0..<rows {
                    let rowRange = (blockRow &<< blockBits)..<min((blockRow &+ 1) &<< blockBits, height)
                    for blockColumn in 0..<columns {
                        let columnRange = (blockColumn &<< blockBits)..<min((blockColumn &+ 1) &<< blockBits, width)
                        let block = Block(rows: rowRange, columns: columnRange, width: width)
                        let blockIndex = blockRow &* columns &+ blockColumn

                        let left = blockColumn > 0 ? Multipliers(element: elements[blockIndex &- 1]) : nil
                        let top = blockRow > 0 ? Multipliers(element: elements[blockIndex &- columns]) : nil
                        let multipliers = costs.withElementSpan { costs in
                            chooseMultipliers(pixels.span, block, left: left, top: top, costs: costs)
                        }
                        elements[blockIndex] = multipliers.element
                        applyColorTransform(to: &pixels, block, multipliers, histogram: &histogram)

                        pixelsSinceUpdate &+= block.rows.count &* block.columns.count
                        if pixelsSinceUpdate >= costUpdatePixels {
                            pixelsSinceUpdate = 0
                            CostModel.updateCosts(&costs, histogram: histogram, table: table, prior: prior)
                        }
                    }
                }
            }
        }
        return elements
    }

    /// Chooses the multipliers of one block from zero, the multipliers of the blocks to the left
    /// and above, and the block's least squares fit and its neighbors.
    private static func chooseMultipliers(
        _ pixels: Span<UInt32>,
        _ block: Block,
        left: Multipliers?,
        top: Multipliers?,
        costs: Span<UInt32>
    ) -> Multipliers {
        // Sums of products of the signed green, red and blue values.
        var greenGreen: Int64 = 0
        var greenRed: Int64 = 0
        var redRed: Int64 = 0
        var greenBlue: Int64 = 0
        var redBlue: Int64 = 0
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let pixel = pixels[index]
                let green = Int64(Int8(truncatingIfNeeded: pixel &>> 8))
                let red = Int64(Int8(truncatingIfNeeded: pixel &>> 16))
                let blue = Int64(Int8(truncatingIfNeeded: pixel))
                greenGreen &+= green &* green
                greenRed &+= green &* red
                redRed &+= red &* red
                greenBlue &+= green &* blue
                redBlue &+= red &* blue
                index &+= 1
            }
        }

        // red ≈ greenToRed · green / 32, and blue ≈ (greenToBlue · green + redToBlue · red) / 32.
        var fit = Multipliers()
        if greenGreen > 0 {
            fit.greenToRed = clampedMultiplier(32 &* greenRed / greenGreen)
        }
        let determinant = greenGreen &* redRed &- greenRed &* greenRed
        if determinant > 0 {
            fit.greenToBlue = clampedMultiplier(32 &* (greenBlue &* redRed &- redBlue &* greenRed) / determinant)
            fit.redToBlue = clampedMultiplier(32 &* (redBlue &* greenGreen &- greenBlue &* greenRed) / determinant)
        } else if greenGreen > 0 {
            fit.greenToBlue = clampedMultiplier(32 &* greenBlue / greenGreen)
        }

        // Red depends on one multiplier and blue on the other two, so they are chosen apart.
        // Ties keep the earlier candidate, so zero and the neighbors win them.
        var best = Multipliers()
        var bestCost = UInt32.max
        func considerRed(_ greenToRed: Int32) {
            let cost = redCost(pixels, block, greenToRed, costs)
            if cost < bestCost {
                bestCost = cost
                best.greenToRed = greenToRed
            }
        }
        considerRed(0)
        if let left { considerRed(left.greenToRed) }
        if let top { considerRed(top.greenToRed) }
        considerRed(fit.greenToRed)
        considerRed(clampedMultiplier(Int64(fit.greenToRed) &- 1))
        considerRed(clampedMultiplier(Int64(fit.greenToRed) &+ 1))

        bestCost = UInt32.max
        func considerBlue(_ greenToBlue: Int32, _ redToBlue: Int32) {
            let cost = blueCost(pixels, block, greenToBlue, redToBlue, costs)
            if cost < bestCost {
                bestCost = cost
                best.greenToBlue = greenToBlue
                best.redToBlue = redToBlue
            }
        }
        considerBlue(0, 0)
        if let left { considerBlue(left.greenToBlue, left.redToBlue) }
        if let top { considerBlue(top.greenToBlue, top.redToBlue) }
        considerBlue(fit.greenToBlue, fit.redToBlue)
        considerBlue(clampedMultiplier(Int64(fit.greenToBlue) &- 1), fit.redToBlue)
        considerBlue(clampedMultiplier(Int64(fit.greenToBlue) &+ 1), fit.redToBlue)
        considerBlue(fit.greenToBlue, clampedMultiplier(Int64(fit.redToBlue) &- 1))
        considerBlue(fit.greenToBlue, clampedMultiplier(Int64(fit.redToBlue) &+ 1))
        return best
    }

    private static func clampedMultiplier(_ value: Int64) -> Int32 {
        Int32(truncatingIfNeeded: min(max(value, -128), 127))
    }

    /// The estimated cost of a block's red channel after the transform.
    private static func redCost(_ pixels: Span<UInt32>, _ block: Block, _ greenToRed: Int32, _ costs: Span<UInt32>)
        -> UInt32
    {
        var total: UInt32 = 0
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let pixel = pixels[index]
                let red = Int32(truncatingIfNeeded: pixel &>> 16) &- Pixel.colorDelta(greenToRed, pixel &>> 8)
                total &+= costs[Int(truncatingIfNeeded: red & 0xFF)]
                index &+= 1
            }
        }
        return total
    }

    /// The estimated cost of a block's blue channel after the transform.
    private static func blueCost(
        _ pixels: Span<UInt32>,
        _ block: Block,
        _ greenToBlue: Int32,
        _ redToBlue: Int32,
        _ costs: Span<UInt32>
    ) -> UInt32 {
        var total: UInt32 = 0
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let pixel = pixels[index]
                let blue =
                    Int32(truncatingIfNeeded: pixel) &- Pixel.colorDelta(greenToBlue, pixel &>> 8)
                    &- Pixel.colorDelta(redToBlue, pixel &>> 16)
                total &+= costs[256 &+ Int(truncatingIfNeeded: blue & 0xFF)]
                index &+= 1
            }
        }
        return total
    }

    /// Applies the multipliers to a block and adds the new red and blue values to the histogram.
    private static func applyColorTransform(
        to pixels: inout MutableSpan<UInt32>,
        _ block: Block,
        _ multipliers: Multipliers,
        histogram: inout [UInt32]
    ) {
        for row in block.rows {
            var index = row &* block.width &+ block.columns.lowerBound
            let end = row &* block.width &+ block.columns.upperBound
            while index < end {
                let pixel = pixels[index]
                let green = pixel &>> 8
                let red =
                    UInt32(
                        truncatingIfNeeded: Int32(truncatingIfNeeded: pixel &>> 16)
                            &- Pixel.colorDelta(multipliers.greenToRed, green)
                    ) & 0xFF
                // Blue is predicted from the red value before the transform, as decoders restore it.
                let blue =
                    UInt32(
                        truncatingIfNeeded: Int32(truncatingIfNeeded: pixel)
                            &- Pixel.colorDelta(multipliers.greenToBlue, green)
                            &- Pixel.colorDelta(multipliers.redToBlue, pixel &>> 16)
                    ) & 0xFF
                pixels[index] = (pixel & 0xFF00_FF00) | red &<< 16 | blue
                histogram[Int(truncatingIfNeeded: red)] &+= 1
                histogram[256 &+ Int(truncatingIfNeeded: blue)] &+= 1
                index &+= 1
            }
        }
    }
}
