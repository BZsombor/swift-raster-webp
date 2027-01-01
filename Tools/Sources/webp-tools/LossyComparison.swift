import Foundation
import RasterWebP

/// The settings that are compared: this package's efforts and two methods of libwebp, whose
/// default is 4 and whose slowest is 6.
private struct Encoder: Sendable {
    let title: String
    let effort: String?
    let method: Int

    func arguments(quality: Int, runs: Int, source: URL, output: URL) -> [String] {
        effort.map { ["encode-lossy", $0, String(quality), String(runs), source.path, output.path] }
            ?? ["-encode-lossy", String(method), String(quality), String(runs), source.path, output.path]
    }
}

private let encoders =
    efforts.map { Encoder(title: "`\($0.name)`", effort: $0.name, method: 0) }
    + [4, 6].map { Encoder(title: "`-m \($0)`", effort: nil, method: $0) }

/// The encoder that the others are compared with: the default of `cwebp`.
private let reference = 3

private let qualities = [30, 50, 75, 90]
private let defaultQuality = 75

/// The size of a file and its three measures of quality, in decibels.
private struct Sample: Sendable {
    var bytes: Double
    var measures: [Double]
}

private let measureTitles = ["RGB PSNR", "luma PSNR", "luma SSIM"]

/// Compares the lossy encoder with libwebp's on the photos and screenshots of the encoder corpus.
///
/// Files are compared at equal quality: for each measure of quality, the size of the files is
/// interpolated between the quality settings, and the difference is averaged over the range that
/// both encoders cover. libwebp decodes every file.
func compareLossyEncoders(corpus: URL, categories: [String]) throws {
    let images = try loadCorpus(corpus).filter { categories.contains($0.category) }
    guard !images.isEmpty else {
        throw ToolFailure(description: "No images in \(corpus.path). Run Scripts/fetch-encoder-corpus.sh first.")
    }

    try withTemporaryDirectory { work in
        let oracle = try buildEncoderOracle(in: work)
        @Sendable func source(_ image: Int) -> URL { work.appendingPathComponent("\(image).pam") }
        for (index, image) in images.enumerated() {
            try writePAM(try WebPDecoder.decode([UInt8](try Data(contentsOf: image.file))), to: source(index))
        }

        // Sizes and qualities do not depend on the load of the machine, so they are measured in
        // parallel. The times follow one by one.
        let jobs = images.indices.flatMap { image in
            encoders.indices.flatMap { encoder in qualities.map { (image: image, encoder: encoder, quality: $0) } }
        }
        let results = Results<Sample>(count: jobs.count)
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            let job = jobs[index]
            let output = work.appendingPathComponent("\(index).webp")
            results.store(at: index) {
                let encoder = encoders[job.encoder]
                let arguments = encoder.arguments(
                    quality: job.quality,
                    runs: 1,
                    source: source(job.image),
                    output: output
                )
                let program = encoder.effort == nil ? oracle.path : CommandLine.arguments[0]
                let encoded = try measure(program, arguments, images[job.image].key)
                let quality = try runTool(oracle.path, ["-quality", source(job.image).path, output.path])
                let measures = quality.output.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                guard quality.succeeded, measures.count == measureTitles.count else {
                    throw ToolFailure(description: "\(images[job.image].key): \(quality.output)")
                }
                try FileManager.default.removeItem(at: output)
                return Sample(bytes: Double(encoded.bytes), measures: measures)
            }
        }
        let samples = try results.values()
        func curve(_ image: Int, _ encoder: Int) -> [Sample] {
            let start = (image * encoders.count + encoder) * qualities.count
            return Array(samples[start..<(start + qualities.count)])
        }

        let groups = Dictionary(grouping: images.indices) { images[$0].category }.sorted { $0.key < $1.key }
        let header = "| Category | " + encoders.map(\.title).joined(separator: " | ") + " |"
        let rule = "|---|" + String(repeating: "---:|", count: encoders.count)

        print("Size at equal quality, compared with `-m 4` (\(measureTitles.joined(separator: " / "))):\n")
        print(header + "\n" + rule)
        for (category, members) in groups {
            let cells = encoders.indices.map { encoder in
                measureTitles.indices.map { measure in
                    let logarithms = members.map {
                        logarithmicDifference(curve($0, reference), curve($0, encoder), measure: measure)
                    }
                    let average = logarithms.reduce(0, +) / Double(logarithms.count)
                    return String(format: "%+.1f%%", (exp(average) - 1) * 100)
                }.joined(separator: " / ")
            }
            print("| \(category) | " + cells.joined(separator: " | ") + " |")
        }

        let quality = qualities.firstIndex(of: defaultQuality) ?? 0
        print("\nSize and SSIM in decibels at quality \(defaultQuality):\n\n\(header)\n\(rule)")
        for (category, members) in groups {
            let cells = encoders.indices.map { encoder in
                let selected = members.map { curve($0, encoder)[quality] }
                let bytes = selected.reduce(0) { $0 + $1.bytes }
                let similarity = selected.reduce(0) { $0 + $1.measures[2] } / Double(selected.count)
                return String(format: "%.0f KB, %.2f", bytes / 1024, similarity)
            }
            print("| \(category) | " + cells.joined(separator: " | ") + " |")
        }

        let output = work.appendingPathComponent("output.webp")
        var speeds: [String] = []
        var memory: [String] = []
        for (category, members) in groups {
            var speedCells: [String] = []
            var memoryCells: [String] = []
            for encoder in encoders {
                let program = encoder.effort == nil ? oracle.path : CommandLine.arguments[0]
                let results = try members.map { image in
                    let arguments = encoder.arguments(
                        quality: defaultQuality,
                        runs: 3,
                        source: source(image),
                        output: output
                    )
                    return try measure(program, arguments, images[image].key)
                }
                let pixelCount = members.reduce(0) { $0 + images[$1].pixelCount }
                let milliseconds = results.reduce(0) { $0 + $1.milliseconds }
                let growth = results.reduce(0) { $0 + $1.memoryGrowth }
                speedCells.append(String(format: "%.1f Mpx/s", Double(pixelCount) / 1000 / milliseconds))
                memoryCells.append(String(format: "%.2f B/px", Double(growth) / Double(pixelCount)))
            }
            speeds.append("| \(category) | " + speedCells.joined(separator: " | ") + " |")
            memory.append("| \(category) | " + memoryCells.joined(separator: " | ") + " |")
        }
        print("\nSpeed at quality \(defaultQuality):\n\n\(header)\n\(rule)\n" + speeds.joined(separator: "\n"))
        print("\nPeak heap growth, the file included:\n\n\(header)\n\(rule)\n" + memory.joined(separator: "\n"))
    }
}

/// Encodes a PAM file with loss in a process of its own, like ``encodeOne``.
func encodeLossy(effort name: String, quality: Int, runs: Int, source: URL, output: URL) throws {
    guard let effort = efforts.first(where: { $0.name == name })?.effort else {
        throw ToolFailure(description: "Unknown effort \(name)")
    }
    let (width, height, pixels) = try readPAM(source)
    let options = WebPLossyEncodingOptions(quality: quality, effort: effort)
    let file = try measureEncoding(runs: runs) {
        try WebPEncoder.encodeLossy(pixels, width: width, height: height, options: options)
    }
    try Data(file).write(to: output)
}

/// How much larger the files of `candidate` are than those of `reference` at the same quality, as
/// the average difference of the logarithms of their sizes.
private func logarithmicDifference(_ reference: [Sample], _ candidate: [Sample], measure: Int) -> Double {
    func points(_ samples: [Sample]) -> [(quality: Double, size: Double)] {
        samples.map { ($0.measures[measure], log($0.bytes)) }.sorted { $0.0 < $1.0 }
    }
    func size(_ points: [(quality: Double, size: Double)], at quality: Double) -> Double {
        for (start, end) in zip(points, points.dropFirst()) where quality <= end.quality {
            guard end.quality > start.quality else { return start.size }
            return start.size + (end.size - start.size) * (quality - start.quality) / (end.quality - start.quality)
        }
        return points[points.count - 1].size
    }
    let first = points(reference)
    let second = points(candidate)
    let lowest = max(first[0].quality, second[0].quality)
    let highest = min(first[first.count - 1].quality, second[second.count - 1].quality)
    let steps = 50
    return (0...steps).reduce(0) { sum, step in
        let quality = lowest + (highest - lowest) * Double(step) / Double(steps)
        return sum + size(second, at: quality) - size(first, at: quality)
    } / Double(steps + 1)
}

/// Collects the results of parallel measurements.
final class Results<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<Value, any Error>?]

    init(count: Int) {
        results = Array(repeating: nil, count: count)
    }

    func store(at index: Int, _ measurement: () throws -> Value) {
        let result = Result(catching: measurement)
        lock.withLock { results[index] = result }
    }

    func values() throws -> [Value] {
        try results.compactMap { try $0?.get() }
    }
}
