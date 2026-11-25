import Foundation
import RasterWebP

/// The `cwebp -z` presets that the encoder is measured against.
private let libwebpLevels = [0, 1, 3, 6, 9]

/// The level whose sizes the others are compared with: the default of `cwebp -lossless`.
private let referenceLevel = 6

/// One image of the encoder corpus: a lossless WebP file in a directory named after its category.
private struct CorpusImage {
    let category: String
    let file: URL
    let width: Int
    let height: Int

    var key: String { "\(category)/\(file.lastPathComponent)" }
    var pixelCount: Int { width * height }
}

/// What one encoding of one image produced.
private struct EncodingResult {
    let bytes: Int
    let milliseconds: Double
    let memoryGrowth: Int
}

/// Measures libwebp's lossless encoder on every image of the encoder corpus, at every level in
/// `libwebpLevels`, and prints the totals per category.
///
/// Measuring the slowest level takes minutes, so the results are kept in `cache` and reused
/// while the libwebp version stays the same.
func compareEncoders(corpus: URL, cache: URL) throws {
    let images = try loadCorpus(corpus)
    guard !images.isEmpty else {
        throw ToolFailure(description: "No images in \(corpus.path). Run Scripts/fetch-encoder-corpus.sh first.")
    }

    try withTemporaryDirectory { work in
        let oracle = try buildLosslessOracle(in: work)
        let version = try runTool(oracle.path, ["-version"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var results = loadCache(cache, version: version)

        for image in images {
            for level in libwebpLevels where results[cacheKey(image, level)] == nil {
                // The slowest level takes seconds per image, so one run is enough there.
                let runs = level == 9 ? 1 : 3
                let output = try runTool(oracle.path, ["-encode", String(level), String(runs), image.file.path])
                let fields = output.output.split(whereSeparator: \.isWhitespace)
                guard output.succeeded, fields.count == 3,
                    let bytes = Int(fields[0]), let milliseconds = Double(fields[1]), let growth = Int(fields[2])
                else {
                    throw ToolFailure(description: "lossless-oracle failed on \(image.key): \(output.output)")
                }
                results[cacheKey(image, level)] = EncodingResult(
                    bytes: bytes,
                    milliseconds: milliseconds,
                    memoryGrowth: growth
                )
            }
            try saveCache(results, version: version, to: cache)
        }

        print("libwebp \(version), \(images.count) images, \(megapixels(images)) Mpx\n")
        try printReport(images: images, results: results)
    }
}

private func cacheKey(_ image: CorpusImage, _ level: Int) -> String {
    "\(image.key)\tlibwebp-z\(level)"
}

private func loadCorpus(_ corpus: URL) throws -> [CorpusImage] {
    let manager = FileManager.default
    let categories = try manager.contentsOfDirectory(at: corpus, includingPropertiesForKeys: [.isDirectoryKey])
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var images: [CorpusImage] = []
    for category in categories {
        let files = try manager.contentsOfDirectory(at: category, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "webp" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            let info = try WebPImageInfo(parsing: [UInt8](try Data(contentsOf: file)))
            images.append(
                CorpusImage(category: category.lastPathComponent, file: file, width: info.width, height: info.height)
            )
        }
    }
    return images
}

private func loadCache(_ cache: URL, version: String) -> [String: EncodingResult] {
    guard let text = try? String(contentsOf: cache, encoding: .utf8) else { return [:] }
    var lines = text.split(separator: "\n")
    guard lines.first == "# libwebp \(version)" else { return [:] }
    lines.removeFirst()

    var results: [String: EncodingResult] = [:]
    for line in lines {
        let fields = line.split(separator: "\t")
        guard fields.count == 5, let bytes = Int(fields[2]), let milliseconds = Double(fields[3]),
            let growth = Int(fields[4])
        else { continue }
        results["\(fields[0])\t\(fields[1])"] = EncodingResult(
            bytes: bytes,
            milliseconds: milliseconds,
            memoryGrowth: growth
        )
    }
    return results
}

private func saveCache(_ results: [String: EncodingResult], version: String, to cache: URL) throws {
    var lines = ["# libwebp \(version)"]
    for (key, result) in results.sorted(by: { $0.key < $1.key }) {
        lines.append("\(key)\t\(result.bytes)\t\(result.milliseconds)\t\(result.memoryGrowth)")
    }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: cache)
}

private func megapixels(_ images: [CorpusImage]) -> String {
    String(format: "%.1f", Double(images.reduce(0) { $0 + $1.pixelCount }) / 1e6)
}

/// Prints the size, speed and memory tables, one row per category and one for the whole corpus.
private func printReport(images: [CorpusImage], results: [String: EncodingResult]) throws {
    // One measurement per image and level, in the order of `libwebpLevels`.
    var measurements: [String: [EncodingResult]] = [:]
    for image in images {
        measurements[image.key] = try libwebpLevels.map { level in
            guard let result = results[cacheKey(image, level)] else {
                throw ToolFailure(description: "No measurement of \(image.key) at -z \(level)")
            }
            return result
        }
    }

    let groups = Dictionary(grouping: images, by: \.category).sorted { $0.key < $1.key } + [("all", images)]
    let header = "| Category | Images | Mpx | " + libwebpLevels.map { "`-z \($0)`" }.joined(separator: " | ") + " |"
    let rule = "|---|---:|---:|" + String(repeating: "---:|", count: libwebpLevels.count)
    let referenceIndex = libwebpLevels.firstIndex(of: referenceLevel) ?? 0

    func total(_ group: [CorpusImage], _ index: Int, _ value: (EncodingResult) -> Double) -> Double {
        group.reduce(0) {
            $0 + value(measurements[$1.key]?[index] ?? EncodingResult(bytes: 0, milliseconds: 0, memoryGrowth: 0))
        }
    }
    func printTable(_ title: String, _ cell: (Int, [CorpusImage]) -> String) {
        print("\(title)\n\n\(header)\n\(rule)")
        for (name, group) in groups {
            let cells = libwebpLevels.indices.map { cell($0, group) }
            print("| \(name) | \(group.count) | \(megapixels(group)) | " + cells.joined(separator: " | ") + " |")
        }
        print()
    }

    printTable("Size, with the share of `-z \(referenceLevel)`:") { index, group in
        let bytes = total(group, index) { Double($0.bytes) }
        let reference = total(group, referenceIndex) { Double($0.bytes) }
        return String(format: "%.0f KB (%.1f%%)", bytes / 1024, bytes / reference * 100)
    }
    printTable("Speed, all pixels divided by all encoding time:") { index, group in
        let seconds = total(group, index) { $0.milliseconds } / 1000
        let speed = Double(group.reduce(0) { $0 + $1.pixelCount }) / 1e6 / seconds
        return String(format: speed < 1 ? "%.2f Mpx/s" : "%.1f Mpx/s", speed)
    }
    printTable("Memory growth during encoding, in bytes per pixel of the largest image:") { index, group in
        guard let largest = group.max(by: { $0.pixelCount < $1.pixelCount }),
            let growth = measurements[largest.key]?[index].memoryGrowth
        else { return "–" }
        return String(format: "%.1f B/px", Double(growth) / Double(largest.pixelCount))
    }
}
