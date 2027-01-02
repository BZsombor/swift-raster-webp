import Foundation
import RasterWebP

private let runCount = 5

/// Compares decoding files that arrive in steps of `step` bytes with decoding them at once, and
/// both with libwebp's `WebPIDecoder`.
func measureIncrementalDecoding(step: Int, files: [URL]) throws {
    try withTemporaryDirectory { work in
        let oracle = try buildIncrementalOracle(in: work)
        print("file, time in steps / at once, libwebp; visible rows at 10, 25, 50, 75 and 90%, libwebp")
        for file in files {
            let bytes = [UInt8](try Data(contentsOf: file))
            let atOnce = try shortestTime { _ = try WebPDecoder.decode(bytes) }
            let inSteps = try shortestTime {
                var decoder = WebPIncrementalDecoder()
                try bytes.withUnsafeBufferPointer { buffer in
                    for end in stride(from: step, to: bytes.count, by: step) + [bytes.count] {
                        try decoder.update(buffer.extracting(..<end).span)
                    }
                }
                // Decoding at once returns an image too.
                precondition(decoder.image()?.height == decoder.decodedRowCount)
            }

            var decoder = WebPIncrementalDecoder()
            var visible: [Int] = []
            for percent in 1...90 {
                try decoder.update(Array(bytes[..<(bytes.count * percent / 100)]))
                if [10, 25, 50, 75, 90].contains(percent) {
                    visible.append(decoder.decodedRowCount)
                }
            }

            let result = try runTool(oracle.path, [String(step), String(runCount), file.path])
            let fields = result.output.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
            guard result.succeeded, fields.count == 7, let height = decoder.info?.height else {
                throw ToolFailure(description: "incremental-oracle could not decode \(file.lastPathComponent)")
            }
            func percentages(_ rows: [Double]) -> String {
                rows.map { String(Int(($0 / Double(height) * 100).rounded())) }.joined(separator: " ")
            }
            print(
                "\(file.lastPathComponent): \(ratio(inSteps, atOnce)), \(ratio(fields[1], fields[0])); "
                    + "\(percentages(visible.map(Double.init))), \(percentages(Array(fields[2...])))"
            )
        }
    }
}

private func ratio(_ time: Double, _ reference: Double) -> String {
    String(format: "%.1f ms (%.2fx)", time, time / reference)
}

/// Returns the shortest time of several runs in milliseconds.
private func shortestTime(_ body: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    var shortest = Double.infinity
    for _ in 0..<runCount {
        let start = clock.now
        try body()
        let elapsed = start.duration(to: clock.now).components
        shortest = min(shortest, Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) * 1e-15)
    }
    return shortest
}
