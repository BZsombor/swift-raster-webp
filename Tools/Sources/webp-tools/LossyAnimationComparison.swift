import Foundation
import RasterWebP

private let qualities = [50, 75, 95]
private let defaultQuality = 75

/// The size of a file and how close its frames are to the encoded ones, in decibels.
private struct Sample: Sendable {
    var bytes: Int
    var psnr: Double
    var ssim: Double
}

/// Compares lossy animations with those of `img2webp -lossy`: size and quality at three quality
/// settings, and speed and memory at the default one.
///
/// The animations are put together from images of the encoder corpus, so they are a repeatable
/// measure of typical changes between frames, not recordings.
func compareLossyAnimations(corpus: URL) throws {
    let animations = try makeAnimations(corpus: corpus) + makeLossyAnimations(corpus: corpus)

    try withTemporaryDirectory { work in
        let encoder = try buildEncoderOracle(in: work)
        let decoder = try buildAnimationOracle(in: work)
        let sources = try animations.enumerated().map { animation, value in
            try value.frames.enumerated().map { index, frame in
                let source = work.appendingPathComponent("\(animation)-\(index).pam")
                try frame.writePAM(to: source)
                return source.path
            }
        }
        /// Encodes an animation with this package at an effort, or with libwebp.
        @Sendable func encode(_ animation: Int, effort: String?, quality: Int, runs: Int, to file: URL) throws
            -> EncodingResult
        {
            let common = [String(quality), String(runs), file.path] + sources[animation]
            let arguments = effort.map { ["encode-lossy-animation", $0] + common } ?? ["-animate-lossy"] + common
            return try measure(
                effort == nil ? encoder.path : CommandLine.arguments[0],
                arguments,
                animations[animation].name
            )
        }

        // Sizes and qualities do not depend on the load of the machine, so they are measured in
        // parallel. The times follow one by one.
        let jobs = animations.indices.flatMap { animation in
            qualities.flatMap { quality in
                ["balanced", nil].map { (animation: animation, quality: quality, effort: $0) }
            }
        }
        let results = Results<Sample>(count: jobs.count)
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            let job = jobs[index]
            results.store(at: index) {
                let file = work.appendingPathComponent("\(index).webp")
                let result = try encode(job.animation, effort: job.effort, quality: job.quality, runs: 1, to: file)
                let (name, frames) = animations[job.animation]
                guard try decodeAnimation(file) == renderAnimation(file, oracle: decoder) else {
                    throw ToolFailure(description: "The decoders disagree on \(name)")
                }
                let (psnr, ssim) = try similarity(of: file, to: frames, name)
                return Sample(bytes: result.bytes, psnr: psnr, ssim: ssim)
            }
        }
        let samples = try results.values()

        for (index, quality) in qualities.enumerated() {
            print("Quality \(quality), this package and `img2webp -lossy`:\n")
            print("| Animation | Bytes | `img2webp` | Difference | PSNR | `img2webp` | SSIM | `img2webp` |")
            print("|---|---:|---:|---:|---:|---:|---:|---:|")
            var ratio = 0.0
            var gains = (psnr: 0.0, ssim: 0.0)
            for (animation, value) in animations.enumerated() {
                let start = (animation * qualities.count + index) * 2
                let (ours, reference) = (samples[start], samples[start + 1])
                let logarithm = log(Double(ours.bytes) / Double(reference.bytes))
                ratio += logarithm / Double(animations.count)
                gains.psnr += (ours.psnr - reference.psnr) / Double(animations.count)
                gains.ssim += (ours.ssim - reference.ssim) / Double(animations.count)
                let difference = String(format: "%+.1f%%", (exp(logarithm) - 1) * 100)
                let measures = [ours.psnr, reference.psnr, ours.ssim, reference.ssim]
                    .map { String(format: "%.2f", $0) }.joined(separator: " | ")
                print("| \(value.name) | \(ours.bytes) | \(reference.bytes) | \(difference) | \(measures) |")
            }
            let summary = String(format: "%+.1f%% | | %+.2f | | %+.2f", (exp(ratio) - 1) * 100, gains.psnr, gains.ssim)
            print("| **Mean** | | | \(summary) | |\n")
        }

        let titles = efforts.map { Optional($0.name) } + [nil]
        let file = work.appendingPathComponent("animation.webp")
        print("Time in milliseconds and peak heap growth in bytes per pixel, the file included:\n")
        print("| Animation | " + titles.map { "`\($0 ?? "img2webp")`" }.joined(separator: " | ") + " |")
        print("|---|" + String(repeating: "---:|", count: titles.count))
        for (animation, value) in animations.enumerated() {
            let pixelCount = Double(value.frames[0].width * value.frames[0].height)
            let cells = try titles.map { effort in
                let result = try encode(animation, effort: effort, quality: defaultQuality, runs: 3, to: file)
                return String(format: "%.0f, %.1f", result.milliseconds, Double(result.memoryGrowth) / pixelCount)
            }
            print("| \(value.name) | " + cells.joined(separator: " | ") + " |")
        }
    }
}

/// Encodes PAM files as a lossy animation in a process of its own, like ``encodeOne``.
func encodeLossyAnimation(effort name: String, quality: Int, runs: Int, sources: [URL], output: URL) throws {
    guard let effort = efforts.first(where: { $0.name == name })?.effort else {
        throw ToolFailure(description: "Unknown effort \(name)")
    }
    let frames = try sources.map(readPAM)
    let options = WebPLossyEncodingOptions(quality: quality, effort: effort)
    let file = try measureEncoding(runs: runs) {
        var encoder = try WebPAnimationEncoder(width: frames[0].width, height: frames[0].height)
        for frame in frames {
            try encoder.appendLossy(frame.pixels, duration: .milliseconds(40), options: options)
        }
        return try encoder.finish()
    }
    try Data(file).write(to: output)
}

/// Compares the frames that are shown every 40 milliseconds with the encoded ones: the PSNR of their
/// colors over gray, and the structural similarity of their luma. Alpha must be the same.
private func similarity(of file: URL, to frames: [TestImage], _ name: String) throws -> (Double, Double) {
    var decoder = try WebPAnimationDecoder([UInt8](try Data(contentsOf: file)))
    var error = 0.0
    var similarity = 0.0
    var windowCount = 0
    var shown = try decoder.nextFrame()
    for (index, frame) in frames.enumerated() {
        // libwebp stores equal frames as one, which is shown for longer.
        while let current = shown, current.timestamp + current.duration <= .milliseconds(40 * index),
            let next = try decoder.nextFrame()
        {
            shown = next
        }
        guard let pixels = shown?.image.pixels else {
            throw ToolFailure(description: "\(name) has no frames")
        }
        var first = [Float](repeating: 0, count: frame.width * frame.height)
        var second = first
        for pixel in first.indices {
            let start = pixel * 4
            guard frame.pixels[start + 3] == pixels[start + 3] else {
                throw ToolFailure(description: "The alpha of \(name) differs in frame \(index)")
            }
            let alpha = Float(pixels[start + 3]) / 255
            for (channel, weight) in [Float(0.299), 0.587, 0.114].enumerated() {
                let expected = Float(frame.pixels[start + channel]) * alpha + 128 * (1 - alpha)
                let actual = Float(pixels[start + channel]) * alpha + 128 * (1 - alpha)
                error += Double((expected - actual) * (expected - actual))
                first[pixel] += weight * expected
                second[pixel] += weight * actual
            }
        }
        for y in stride(from: 0, through: frame.height - 8, by: 4) {
            for x in stride(from: 0, through: frame.width - 8, by: 4) {
                similarity += windowSimilarity(first, second, start: y * frame.width + x, width: frame.width)
                windowCount += 1
            }
        }
    }
    let valueCount = Double(frames.count * frames[0].width * frames[0].height * 3)
    return (
        10 * log10(65025 / max(error / valueCount, 1e-5)),
        -10 * log10(max(1 - similarity / Double(windowCount), 1e-9))
    )
}

/// The structural similarity of two windows of 8x8 values.
private func windowSimilarity(_ first: [Float], _ second: [Float], start: Int, width: Int) -> Double {
    var (sumA, sumB, squaresA, squaresB, products): (Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0)
    for row in 0..<8 {
        for index in start + row * width..<start + row * width + 8 {
            let (a, b) = (first[index], second[index])
            sumA += a
            sumB += b
            squaresA += a * a
            squaresB += b * b
            products += a * b
        }
    }
    let (meanA, meanB) = (sumA / 64, sumB / 64)
    let variances = squaresA / 64 - meanA * meanA + squaresB / 64 - meanB * meanB
    let covariance = products / 64 - meanA * meanB
    let numerator = (2 * meanA * meanB + 6.5025) * (2 * covariance + 58.5225)
    return Double(numerator / ((meanA * meanA + meanB * meanB + 6.5025) * (variances + 58.5225)))
}
