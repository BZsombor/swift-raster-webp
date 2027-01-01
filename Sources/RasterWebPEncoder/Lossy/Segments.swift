internal import RasterWebPCore

/// Divides the macroblocks into up to four segments with their own quantizers. RFC 6386,
/// section 9.3.
///
/// Errors are easier to see in smooth areas than in busy ones, so busier segments get larger
/// steps.
struct Segments {
    /// The number of different values of ``activity(of:)``.
    private static var activityLevels: Int { 256 }

    /// The quantizer index of each segment.
    let quantizerIndexes: [Int]

    /// The segment of a macroblock for each value of ``activity(of:)``.
    let segmentOfActivity: [UInt8]

    /// The number of macroblocks in each segment.
    let sizes: [Int]

    /// Uses the same quantizer everywhere.
    init(quantizer: BaseQuantizer, macroblockCount: Int) {
        quantizerIndexes = [quantizer.index(scaledBy: 0)]
        segmentOfActivity = [UInt8](repeating: 0, count: Self.activityLevels)
        sizes = [macroblockCount]
    }

    /// Groups macroblocks of similar activity.
    ///
    /// - Parameters:
    ///   - activities: The activity of every macroblock.
    ///   - weight: The logarithm of the step grows by `weight / 256` times the logarithm of the
    ///     activity.
    init(quantizer: BaseQuantizer, activities: [UInt8], weight: Int) {
        var histogram = [Int](repeating: 0, count: Self.activityLevels)
        for activity in activities {
            histogram[Int(activity)] += 1
        }
        func center(_ range: Range<Int>) -> Int? {
            let count = histogram[range].reduce(0, +)
            guard count > 0 else { return nil }
            return zip(range, histogram[range]).reduce(count / 2) { $0 + $1.0 * $1.1 } / count
        }
        let used = histogram.indices.filter { histogram[$0] > 0 }
        let lowest = used.first ?? 0
        let highest = used.last ?? 0

        // Start with four ranges of the same width. Then move the bounds between two segments to
        // the middle of their averages a few times.
        var bounds = (0...4).map { $0 == 4 ? Self.activityLevels : $0 == 0 ? 0 : lowest + (highest - lowest) * $0 / 4 }
        var centers = [Int](repeating: 0, count: 4)
        for _ in 0..<8 {
            for segment in 0..<4 {
                let range = bounds[segment]..<bounds[segment + 1]
                centers[segment] = center(range) ?? (range.lowerBound + range.upperBound) / 2
            }
            for segment in 1..<4 {
                bounds[segment] = (centers[segment - 1] + centers[segment] + 1) / 2
            }
        }

        let average = center(0..<Self.activityLevels) ?? 0
        var indexes: [Int] = []
        var sizes: [Int] = []
        var segmentOfActivity = [UInt8](repeating: 0, count: Self.activityLevels)
        for segment in 0..<4 {
            let range = bounds[segment]..<bounds[segment + 1]
            let size = histogram[range].reduce(0, +)
            guard size > 0 else { continue }
            let offset = (centers[segment] - average) * weight << 16 / (Self.activityUnit * 256)
            let index = quantizer.index(scaledBy: offset)
            if index == indexes.last {
                sizes[sizes.count - 1] += size
            } else {
                indexes.append(index)
                sizes.append(size)
            }
            for activity in range {
                segmentOfActivity[activity] = UInt8(indexes.count - 1)
            }
        }
        quantizerIndexes = indexes
        self.segmentOfActivity = segmentOfActivity
        self.sizes = sizes
    }

    /// The probabilities of the three branches that code a segment, section 10.
    var probabilities: [UInt8] {
        let sizes = sizes + [Int](repeating: 0, count: 4 - sizes.count)
        func probability(_ falseCount: Int, _ trueCount: Int) -> UInt8 {
            falseCount + trueCount == 0 ? 255 : UInt8(max(1, falseCount * 255 / (falseCount + trueCount)))
        }
        return [
            probability(sizes[0] + sizes[1], sizes[2] + sizes[3]), probability(sizes[0], sizes[1]),
            probability(sizes[2], sizes[3]),
        ]
    }

    /// The value by which ``activity(of:)`` grows when the variance doubles.
    private static var activityUnit: Int { 24 }

    /// How busy a macroblock is: the logarithm of the variance of the pixels, averaged over its
    /// 4x4 luma blocks.
    static func activity(of blocks: Span<PixelBlock>, log2Table: Span<UInt32>) -> Int {
        var total: UInt32 = 0
        for index in 0..<16 {
            let pixels = SIMD16<Int32>(truncatingIfNeeded: blocks[index])
            let sum = pixels.laneSum
            // 256 times the variance.
            let variance = 16 &* (pixels &* pixels).laneSum &- sum &* sum
            // 20 is small compared with a variance that can be seen, and hides noise below it.
            total &+= CostModel.log2(UInt32(variance) &+ 20 &* 256, table: log2Table)
        }
        // The smallest logarithm is log2(20 * 256), a little above 12.
        let average = Int(total &>> 4) &- 12 &<< 16
        return min((average &* activityUnit) &>> 16, activityLevels - 1)
    }
}

/// The quantizer that a quality asks for, before segments adapt it.
struct BaseQuantizer {
    /// The logarithm of the step of AC coefficients, with 16 fraction bits.
    private let logStep: Int

    /// The quantizer index for every tenth quality, in tenths, with finer steps where files are
    /// large. At these values, photos have the size and the structural similarity that users
    /// know from libwebp at the same quality.
    private static let indexes: [(quality: Int, index: Int)] = [
        (0, 1180), (5, 830), (10, 730), (20, 605), (30, 517), (40, 428), (50, 360), (60, 308),
        (70, 261), (75, 238), (80, 178), (85, 126), (90, 74), (95, 25), (100, 0),
    ]

    init(quality: Int) {
        let quality = min(max(quality, 0), 100)
        let upper = Self.indexes.firstIndex { $0.quality >= quality } ?? 0
        let end = Self.indexes[upper]
        let start = Self.indexes[max(upper - 1, 0)]
        var index = end.index
        if end.quality > quality {
            index += (start.index - end.index) * (end.quality - quality) / (end.quality - start.quality)
        }
        let whole = Self.logStep(index / 10)
        logStep = whole + (Self.logStep(min(index / 10 + 1, 127)) - whole) * (index % 10) / 10
    }

    /// The step of AC coefficients. Its square root is about the error of a pixel that the encoder
    /// causes, as measured on photos at qualities from 50 to 95.
    var acStep: Int { Int(VP8Tables.acQuantizers[index(scaledBy: 0)]) }

    /// The quantizer index whose step is the closest to the base step times `2^(offset / 65536)`.
    func index(scaledBy offset: Int) -> Int {
        var best = (index: 0, distance: Int.max)
        for index in 0..<128 {
            let distance = abs(Self.logStep(index) - logStep - offset)
            if distance < best.distance {
                best = (index, distance)
            }
        }
        return best.index
    }

    private static func logStep(_ index: Int) -> Int {
        Int(CostModel.log2Table[Int(VP8Tables.acQuantizers[index])])
    }
}
