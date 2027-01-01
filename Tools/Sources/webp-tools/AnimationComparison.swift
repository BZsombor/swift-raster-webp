import Foundation
import RasterWebP

/// Compares the size, speed and memory of encoding animations with libwebp's `WebPAnimEncoder`.
///
/// The animations are put together from images of the encoder corpus: they are a repeatable
/// measure of typical changes between frames, not recordings. `WebPAnimDecoder` must render every
/// file that this package writes to the encoded frames.
func compareAnimations(corpus: URL) throws {
    let animations = try makeAnimations(corpus: corpus)
    let titles = efforts.map { "`\($0.name)`" } + ["`img2webp`", "`img2webp -min_size`"]
    var results: [[EncodingResult]] = []

    try withTemporaryDirectory { work in
        let decoder = try buildAnimationOracle(in: work)
        let encoder = try buildEncoderOracle(in: work)
        let file = work.appendingPathComponent("animation.webp")
        for (name, frames) in animations {
            let expected = frames.enumerated().map { index, frame in
                OracleFrame(endTime: (index + 1) * 40, hash: frame.pixels.withUnsafeBytes(fnv1a))
            }
            let sources = try frames.enumerated().map { index, frame in
                let source = work.appendingPathComponent("\(index).pam")
                try frame.writePAM(to: source)
                return source.path
            }

            var row: [EncodingResult] = []
            for (effort, _) in efforts {
                let arguments = ["encode-animation", effort, "3", file.path] + sources
                row.append(try measure(CommandLine.arguments[0], arguments, name))
                guard try renderAnimation(file, oracle: decoder) == expected else {
                    throw ToolFailure(description: "WebPAnimDecoder renders \(name) differently")
                }
            }
            for setting in ["default", "smallest"] {
                row.append(try measure(encoder.path, ["-animate", setting, "3"] + sources, name))
            }
            results.append(row)
        }
    }

    func printTable(_ title: String, _ format: String, _ value: (EncodingResult, Double) -> Double) {
        print("\(title)\n\n| Animation | " + titles.joined(separator: " | ") + " |")
        print("|---|" + String(repeating: "---:|", count: titles.count))
        var logarithms = [Double](repeating: 0, count: titles.count)
        for ((name, frames), row) in zip(animations, results) {
            let pixelCount = Double(frames[0].width * frames[0].height)
            let values = row.map { value($0, pixelCount) }
            for index in values.indices {
                logarithms[index] += log(values[index]) / Double(animations.count)
            }
            print("| \(name) | " + values.map { String(format: format, $0) }.joined(separator: " | ") + " |")
        }
        let shares = logarithms.map { String(format: "%.1f%%", exp($0 - logarithms[efforts.count]) * 100) }
        print("| **Geometric mean** | " + shares.joined(separator: " | ") + " |\n")
    }
    printTable("Size in bytes:", "%.0f") { result, _ in Double(result.bytes) }
    printTable("Time in milliseconds:", "%.1f") { result, _ in result.milliseconds }
    printTable("Peak heap growth, the file included, in bytes per pixel of the canvas:", "%.1f") {
        Double($0.memoryGrowth) / $1
    }
}

/// Encodes random animations and checks that `WebPAnimDecoder` and this package's decoder render
/// each file the same: with the right times and alpha, and with the exact pixels of every lossless
/// frame, also after lossy ones.
func runAnimationEncoderDifferentialTest(iterations: Int, seed: UInt64) throws {
    var generator = SplitMix64(state: seed)
    var mismatchCount = 0
    var frameCount = 0

    try withTemporaryDirectory { work in
        let oracle = try buildAnimationOracle(in: work)
        let file = work.appendingPathComponent("animation.webp")
        for iteration in 0..<iterations {
            var image = randomFrameImage(
                width: 1 + generator.next(upTo: 96),
                height: 1 + generator.next(upTo: 96),
                &generator
            )
            var encoder = try WebPAnimationEncoder(width: image.width, height: image.height)
            // The pixels that every frame must show, only their alpha for a lossy frame.
            var expected: [(endTime: Int, pixels: [UInt8], isLossy: Bool)] = []
            var endTime = 0
            let lossyShare = generator.next(upTo: 3)
            for _ in 0..<1 + generator.next(upTo: 8) {
                let duration = generator.next(upTo: 100_000)
                endTime += duration
                let effort = efforts[generator.next(upTo: efforts.count)].effort
                let isLossy = generator.next(upTo: 2) < lossyShare
                var shown = image.pixels
                if isLossy {
                    let options = WebPLossyEncodingOptions(quality: generator.next(upTo: 101), effort: effort)
                    try encoder.appendLossy(shown, duration: .microseconds(duration), options: options)
                } else {
                    let options = WebPLosslessEncodingOptions(
                        effort: effort,
                        preservesTransparentColor: generator.next(upTo: 4) != 0
                    )
                    try encoder.appendLossless(shown, duration: .microseconds(duration), options: options)
                    if !options.preservesTransparentColor {
                        for index in stride(from: 0, to: shown.count, by: 4) where shown[index + 3] == 0 {
                            shown.replaceSubrange(index..<index + 4, with: [0, 0, 0, 0])
                        }
                    }
                }
                expected.append(((endTime + 500) / 1000, shown, isLossy))
                change(&image, &generator)
            }
            let bytes = try encoder.finish()
            try Data(bytes).write(to: file)
            frameCount += expected.count

            var decoder = try WebPAnimationDecoder(bytes)
            var isRight = decoder.frames.count == expected.count
            for frame in expected {
                guard let pixels = try decoder.nextFrame()?.image.pixels else { break }
                isRight =
                    isRight
                    && (frame.isLossy
                        ? stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == frame.pixels[$0] }
                        : pixels == frame.pixels)
            }
            let decoded = try decodeAnimation(file)
            if try !isRight || decoded.map(\.endTime) != expected.map(\.endTime)
                || renderAnimation(file, oracle: oracle) != decoded
            {
                mismatchCount += 1
                print("mismatch at iteration \(iteration)")
            }
        }
    }

    print("Checked \(iterations) encoded animations with \(frameCount) frames, found \(mismatchCount) mismatches")
    if mismatchCount > 0 {
        throw ToolFailure(description: "A decoder disagrees with the animation encoder")
    }
}

/// Changes a random rectangle: to one color, which may be translucent or transparent, to noise, or
/// in a few pixels only. Now and then nothing changes.
private func change(_ image: inout TestImage, _ generator: inout SplitMix64) {
    let kind = generator.next(upTo: 5)
    let x = generator.next(upTo: image.width)
    let y = generator.next(upTo: image.height)
    let width = 1 + generator.next(upTo: image.width - x)
    let height = 1 + generator.next(upTo: image.height - y)
    let alpha: UInt8 = [0, 255, 255, generator.byte()][generator.next(upTo: 4)]
    let color = [generator.byte(), generator.byte(), generator.byte(), alpha]
    for row in y..<y + height {
        for column in x..<x + width {
            let index = (row * image.width + column) * 4
            switch kind {
            case 0: return
            case 1: image.pixels.replaceSubrange(index..<index + 4, with: color)
            case 2: image.pixels.replaceSubrange(index..<index + 4, with: [0, 0, 0, 0])
            case 3: image.pixels[index + generator.next(upTo: 3)] = generator.byte()
            default:
                if generator.next(upTo: 30) == 0 {
                    image.pixels.replaceSubrange(index..<index + 4, with: color)
                }
            }
        }
    }
}
