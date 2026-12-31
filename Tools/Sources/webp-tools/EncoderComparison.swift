import Foundation
import RasterWebP

#if canImport(Glibc)
    import Glibc
#endif

/// The `cwebp -z` presets that the encoder is measured against.
private let libwebpLevels = [0, 1, 3, 6, 9]

/// The level whose sizes the others are compared with: the default of `cwebp -lossless`.
private let referenceKey = "libwebp-z6"

/// This package's effort levels, by the names that the command line uses.
let efforts: [(name: String, effort: WebPEncodingEffort)] = [
    ("fast", .fast), ("balanced", .balanced), ("best", .best),
]

/// The cache format: libwebp encodes raw PAM pixels, so no decoder's memory hides the encoder's,
/// and its memory is the peak growth of the heap.
private let cacheFormat = "pam-heap"

/// One column of the report: a libwebp level or one of this package's efforts.
private struct Column {
    let title: String
    let key: String
}

private let columns =
    libwebpLevels.map { Column(title: "`-z \($0)`", key: "libwebp-z\($0)") }
    + efforts.map { Column(title: "`\($0.name)`", key: "swift-\($0.name)") }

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
struct EncodingResult {
    let bytes: Int
    let milliseconds: Double
    let memoryGrowth: Int
}

/// Measures libwebp's lossless encoder at every level in `libwebpLevels`, and this package's
/// encoder at every effort, on every image of the encoder corpus. Prints the totals per category.
///
/// Every file that this package writes is decoded with libwebp and must give back the image.
/// Measuring libwebp's slowest level takes about half an hour, so libwebp's results are kept in
/// `cache` and reused while the libwebp version stays the same.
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
        let pixels = work.appendingPathComponent("image.pam")
        let encoded = work.appendingPathComponent("encoded.webp")

        for image in images {
            let decoded = try WebPDecoder.decode([UInt8](try Data(contentsOf: image.file)))
            try writePAM(decoded, to: pixels)

            for level in libwebpLevels where results[key(image, "libwebp-z\(level)")] == nil {
                // The slowest level takes seconds per image, so one run is enough there.
                let runs = level == 9 ? 1 : 3
                results[key(image, "libwebp-z\(level)")] = try measure(
                    oracle.path,
                    ["-encode", String(level), String(runs), pixels.path],
                    image.key
                )
            }
            try saveCache(results, version: version, to: cache)

            for (name, _) in efforts {
                results[key(image, "swift-\(name)")] = try measure(
                    CommandLine.arguments[0],
                    ["encode-one", name, "3", pixels.path, encoded.path],
                    image.key
                )
                let check = try runTool(oracle.path, ["-verify", image.file.path, encoded.path])
                guard check.succeeded else {
                    throw ToolFailure(description: "libwebp rejects the \(name) file of \(image.key): \(check.output)")
                }
            }
        }

        print("libwebp \(version), \(images.count) images, \(megapixels(images)) Mpx\n")
        try printReport(images: images, results: results)
    }
}

/// Encodes a PAM file in a process of its own, so that no other work shares its heap, and
/// prints the size, the shortest time and the peak growth of the heap during the first run.
/// Unless `preservesTransparentColor`, the encoder may change the color of transparent pixels.
func encodeOne(
    effort name: String,
    runs: Int,
    source: URL,
    output: URL,
    preservesTransparentColor: Bool = true
) throws {
    guard let effort = efforts.first(where: { $0.name == name })?.effort else {
        throw ToolFailure(description: "Unknown effort \(name)")
    }
    let (width, height, pixels) = try readPAM(source)
    let options = WebPLosslessEncodingOptions(effort: effort, preservesTransparentColor: preservesTransparentColor)
    let file = try measureEncoding(runs: runs) {
        try WebPEncoder.encodeLossless(pixels, width: width, height: height, options: options)
    }
    try Data(file).write(to: output)
}

/// Encodes the frames of an animation in a process of its own, like ``encodeOne``. Every frame
/// lasts 40 milliseconds.
func encodeAnimation(effort name: String, runs: Int, sources: [URL], output: URL) throws {
    guard let effort = efforts.first(where: { $0.name == name })?.effort else {
        throw ToolFailure(description: "Unknown effort \(name)")
    }
    let frames = try sources.map(readPAM)
    let options = WebPLosslessEncodingOptions(effort: effort)
    let file = try measureEncoding(runs: runs) {
        var encoder = try WebPAnimationEncoder(width: frames[0].width, height: frames[0].height)
        for frame in frames {
            try encoder.appendLossless(frame.pixels, duration: .milliseconds(40), options: options)
        }
        return try encoder.finish()
    }
    try Data(file).write(to: output)
}

/// Encodes several times and prints the size, the shortest time and the peak growth of the heap
/// during the first run. Returns the file.
private func measureEncoding(runs: Int, _ encode: () throws -> [UInt8]) throws -> [UInt8] {
    let clock = ContinuousClock()
    var best = Double.infinity
    var file: [UInt8] = []
    var growth = 0
    for run in 0..<runs {
        let start = clock.now
        if run == 0 {
            (file, growth) = try HeapPeak.measure(encode)
        } else {
            file = try encode()
        }
        best = min(best, start.duration(to: clock.now) / .milliseconds(1))
    }
    print("\(file.count)\t\(String(format: "%.3f", best))\t\(growth)")
    return file
}

/// Runs a program that prints the size, time and peak growth of the heap of an encoding.
func measure(_ program: String, _ arguments: [String], _ name: String) throws -> EncodingResult {
    let output = try runTool(program, arguments)
    let fields = output.output.split(whereSeparator: \.isWhitespace)
    guard output.succeeded, fields.count == 3,
        let bytes = Int(fields[0]), let milliseconds = Double(fields[1]), let growth = Int(fields[2])
    else {
        throw ToolFailure(description: "\(program) \(arguments.first ?? "") failed on \(name): \(output.output)")
    }
    return EncodingResult(bytes: bytes, milliseconds: milliseconds, memoryGrowth: growth)
}

private func key(_ image: CorpusImage, _ column: String) -> String {
    "\(image.key)\t\(column)"
}

private func writePAM(_ image: WebPImage, to url: URL) throws {
    let header = "P7\nWIDTH \(image.width)\nHEIGHT \(image.height)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
    try (Data(header.utf8) + Data(image.pixels)).write(to: url)
}

private func readPAM(_ url: URL) throws -> (width: Int, height: Int, pixels: [UInt8]) {
    let data = try Data(contentsOf: url)
    guard let end = data.range(of: Data("ENDHDR\n".utf8)) else {
        throw ToolFailure(description: "\(url.lastPathComponent) has no PAM header")
    }
    let header = String(decoding: data[..<end.lowerBound], as: UTF8.self)
    func field(_ name: String) -> Int? {
        header.split(separator: "\n").first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) }
    }
    guard let width = field("WIDTH"), let height = field("HEIGHT"), field("DEPTH") == 4,
        data.count - end.upperBound == width * height * 4
    else {
        throw ToolFailure(description: "\(url.lastPathComponent) is not a four-channel PAM file")
    }
    return (width, height, [UInt8](data[end.upperBound...]))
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

private func cacheHeader(_ version: String) -> String {
    "# libwebp \(version) \(cacheFormat)"
}

private func loadCache(_ cache: URL, version: String) -> [String: EncodingResult] {
    guard let text = try? String(contentsOf: cache, encoding: .utf8) else { return [:] }
    var lines = text.split(separator: "\n")
    guard lines.first.map(String.init) == cacheHeader(version) else { return [:] }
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

/// Saves libwebp's results. This package's results are measured again on every run.
private func saveCache(_ results: [String: EncodingResult], version: String, to cache: URL) throws {
    var lines = [cacheHeader(version)]
    for (key, result) in results.sorted(by: { $0.key < $1.key }) where key.contains("\tlibwebp-") {
        lines.append("\(key)\t\(result.bytes)\t\(result.milliseconds)\t\(result.memoryGrowth)")
    }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: cache)
}

private func megapixels(_ images: [CorpusImage]) -> String {
    String(format: "%.1f", Double(images.reduce(0) { $0 + $1.pixelCount }) / 1e6)
}

/// Prints the size, speed and memory tables, one row per category and one for the whole corpus.
private func printReport(images: [CorpusImage], results: [String: EncodingResult]) throws {
    // One measurement per image and column, in the order of `columns`.
    var measurements: [String: [EncodingResult]] = [:]
    for image in images {
        measurements[image.key] = try columns.map { column in
            guard let result = results[key(image, column.key)] else {
                throw ToolFailure(description: "No measurement of \(image.key) for \(column.key)")
            }
            return result
        }
    }

    let groups = Dictionary(grouping: images, by: \.category).sorted { $0.key < $1.key } + [("all", images)]
    let header = "| Category | Images | Mpx | " + columns.map(\.title).joined(separator: " | ") + " |"
    let rule = "|---|---:|---:|" + String(repeating: "---:|", count: columns.count)
    let referenceIndex = columns.firstIndex { $0.key == referenceKey } ?? 0

    func total(_ group: [CorpusImage], _ index: Int, _ value: (EncodingResult) -> Double) -> Double {
        group.reduce(0) { sum, image in
            sum + (measurements[image.key].map { value($0[index]) } ?? 0)
        }
    }
    func printTable(_ title: String, _ cell: (Int, [CorpusImage]) -> String) {
        print("\(title)\n\n\(header)\n\(rule)")
        for (name, group) in groups {
            let cells = columns.indices.map { cell($0, group) }
            print("| \(name) | \(group.count) | \(megapixels(group)) | " + cells.joined(separator: " | ") + " |")
        }
        print()
    }

    printTable("Size, with the share of `-z 6`:") { index, group in
        let bytes = total(group, index) { Double($0.bytes) }
        let reference = total(group, referenceIndex) { Double($0.bytes) }
        return String(format: "%.0f KB (%.1f%%)", bytes / 1024, bytes / reference * 100)
    }
    printTable("Speed, all pixels divided by all encoding time:") { index, group in
        let seconds = total(group, index) { $0.milliseconds } / 1000
        let speed = Double(group.reduce(0) { $0 + $1.pixelCount }) / 1e6 / seconds
        return String(format: speed < 1 ? "%.2f Mpx/s" : "%.1f Mpx/s", speed)
    }
    printTable("Peak heap growth during encoding, in bytes per pixel of the largest image:") { index, group in
        guard let largest = group.max(by: { $0.pixelCount < $1.pixelCount }),
            let growth = measurements[largest.key]?[index].memoryGrowth
        else { return "–" }
        return String(format: "%.1f B/px", Double(growth) / Double(largest.pixelCount))
    }
}
