/// The transforms that the encoder applies to an image before entropy coding.
enum TransformChoice {
    /// The color indexing transform alone.
    case palette(Palette)

    /// The spatial transforms: subtract green, the predictor, or both, or neither.
    case spatial(subtractsGreen: Bool, predicts: Bool)
}

/// Chooses the transforms for an image by estimating the size of its pixels after each choice.
enum Analysis {
    /// Estimates the size of the image after each candidate and returns the cheapest with its cost.
    ///
    /// The predictor is estimated with one gradient predictor for the whole image, a stand-in
    /// for the modes that the predictor transform chooses block by block. Only every
    /// `rowStep`-th row is counted; the palette always comes from every pixel.
    static func chooseTransforms(
        _ pixels: Span<UInt32>,
        width: Int,
        height: Int,
        rowStep: Int = 1
    ) -> (choice: TransformChoice, cost: UInt64) {
        let palette = Palette(pixels)
        // Histograms of the four channels for the pixels as they are, with green subtracted,
        // as gradient residuals, and as residuals with green subtracted. Alpha and green are the
        // same with and without subtracting green, so those count red and blue only.
        var histograms = [UInt32](repeating: 0, count: 3 * 1024)
        histograms.withMutableElementSpan { histograms in
            var row = 0
            while row < height {
                let rowStart = row &* width
                var column = 0
                while column < width {
                    let index = rowStart &+ column
                    let pixel = pixels[index]
                    let prediction: UInt32
                    if row == 0 {
                        prediction = column == 0 ? 0xFF00_0000 : pixels[index &- 1]
                    } else if column == 0 {
                        prediction = pixels[index &- width]
                    } else {
                        prediction = Pixel.clampAddSubtractFull(
                            pixels[index &- 1],
                            pixels[index &- width],
                            pixels[index &- width &- 1]
                        )
                    }
                    count(pixel, into: &histograms, at: 0)
                    count(Pixel.subtract(pixel, prediction), into: &histograms, at: 1024)
                    countGreenSubtracted(pixel, into: &histograms, at: 2048)
                    countGreenSubtracted(Pixel.subtract(pixel, prediction), into: &histograms, at: 2560)
                    column &+= 1
                }
                row &+= rowStep
            }
        }

        let table = CostModel.log2Table
        return table.withElementSpan { table in
            histograms.withElementSpan { histograms in
                func bits(_ start: Int) -> UInt64 {
                    CostModel.estimatedBits(histograms.extracting(start..<(start &+ 256)), table: table)
                }
                // Channels at offsets 0, 256, 512 and 768: alpha, red, green and blue.
                let direct = bits(0) &+ bits(256) &+ bits(512) &+ bits(768)
                let predicted = bits(1024) &+ bits(1280) &+ bits(1536) &+ bits(1792)
                let greenSubtracted = bits(0) &+ bits(512) &+ bits(2048) &+ bits(2304)
                let predictedGreenSubtracted = bits(1024) &+ bits(1536) &+ bits(2560) &+ bits(2816)

                var best = TransformChoice.spatial(subtractsGreen: false, predicts: false)
                var bestCost = direct
                for (cost, subtractsGreen, predicts) in [
                    (greenSubtracted, true, false), (predicted, false, true), (predictedGreenSubtracted, true, true),
                ] where cost < bestCost {
                    bestCost = cost
                    best = .spatial(subtractsGreen: subtractsGreen, predicts: predicts)
                }

                if let palette {
                    let indexCost = palette.counts.withElementSpan { counts in
                        CostModel.estimatedBits(counts, symbolsPerCode: 1 << palette.widthBits, table: table)
                    }
                    // The table costs about 16 bits per color, once its deltas are coded.
                    let paletteCost = indexCost &+ UInt64(palette.colors.count) &* 16 &<< 16
                    if paletteCost <= bestCost {
                        bestCost = paletteCost
                        best = .palette(palette)
                    }
                }
                return (best, bestCost)
            }
        }
    }

    @inline(always)
    private static func count(_ pixel: UInt32, into histograms: inout MutableSpan<UInt32>, at offset: Int) {
        histograms[offset &+ Int(truncatingIfNeeded: pixel &>> 24)] &+= 1
        histograms[offset &+ 256 &+ Int(truncatingIfNeeded: (pixel &>> 16) & 0xFF)] &+= 1
        histograms[offset &+ 512 &+ Int(truncatingIfNeeded: (pixel &>> 8) & 0xFF)] &+= 1
        histograms[offset &+ 768 &+ Int(truncatingIfNeeded: pixel & 0xFF)] &+= 1
    }

    /// Counts the red and blue channels of a pixel after subtracting green.
    @inline(always)
    private static func countGreenSubtracted(
        _ pixel: UInt32,
        into histograms: inout MutableSpan<UInt32>,
        at offset: Int
    ) {
        let green = (pixel &>> 8) & 0xFF
        let red = ((pixel &>> 16) &- green) & 0xFF
        let blue = (pixel &- green) & 0xFF
        histograms[offset &+ Int(truncatingIfNeeded: red)] &+= 1
        histograms[offset &+ 256 &+ Int(truncatingIfNeeded: blue)] &+= 1
    }
}
