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
        let encoder = try buildLosslessOracle(in: work)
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

/// Encodes frames, each with its duration and options, and returns the size of the file.
@discardableResult
func writeAnimation(
    _ frames: [(image: TestImage, duration: Duration, options: WebPLosslessEncodingOptions)],
    to file: URL
) throws -> Int {
    var encoder = try WebPAnimationEncoder(width: frames[0].image.width, height: frames[0].image.height)
    for frame in frames {
        try encoder.appendLossless(frame.image.pixels, duration: frame.duration, options: frame.options)
    }
    let bytes = try encoder.finish()
    try Data(bytes).write(to: file)
    return bytes.count
}

/// Makes animations of ten frames with different kinds of changes.
private func makeAnimations(corpus: URL) throws -> [(name: String, frames: [TestImage])] {
    func load(_ path: String) throws -> TestImage {
        let image = try WebPDecoder.decode([UInt8](try Data(contentsOf: corpus.appendingPathComponent(path))))
        return TestImage(width: image.width, height: image.height, pixels: image.pixels)
    }
    let photo = try load("photo_kodak/kodim01.webp").cropped(x: 0, y: 0, width: 400, height: 300)
    let otherPhoto = try load("photo_kodak/kodim05.webp")
    let icon = try load("icon_64/actions-list-add.webp")
    let face = try load("icon_64/emotes-face-glasses.webp")
    let sticker = try load("icon_512/emotes-face-glasses.webp")
    let screenshots = corpus.appendingPathComponent("screenshot_web")
    guard
        let name = try FileManager.default.contentsOfDirectory(atPath: screenshots.path)
            .filter({ $0.hasSuffix(".webp") }).min()
    else {
        throw ToolFailure(description: "No screenshots. Run Scripts/fetch-encoder-corpus.sh first.")
    }
    let page = try load("screenshot_web/\(name)")
    let screen = page.cropped(x: 0, y: 0, width: 640, height: 400)
    let empty = TestImage(width: 400, height: 300) { _, _ in (0, 0, 0, 0) }

    func animation(_ name: String, _ frame: (Int) -> TestImage) -> (String, [TestImage]) {
        (name, (0..<10).map(frame))
    }
    var generator = SplitMix64(state: 1)
    return [
        animation("Icon moving over a screenshot") { screen.drawing(icon, x: 20 + $0 * 31, y: 30 + $0 * 17) },
        animation("Two distant icons moving") {
            screen.drawing(icon, x: 10 + $0 * 3, y: 10).drawing(face, x: 560 - $0 * 3, y: 320)
        },
        animation("Scrolling page") { page.cropped(x: 0, y: $0 * 12, width: 640, height: 400) },
        animation("Icon moving over a photo") { photo.drawing(face, x: 10 + $0 * 30, y: 100 + $0 % 3 * 10) },
        animation("Panning over a photo") { otherPhoto.cropped(x: $0 * 4, y: $0 * 2, width: 400, height: 300) },
        animation("Photo with sensor noise") { _ in
            photo.mapping { pixel in
                let noise = generator.next(upTo: 4) == 0 ? generator.next(upTo: 4) - 1 : 0
                return pixel.map { UInt8(clamping: Int($0) + noise) }
            }
        },
        animation("Photo with scattered changes") { _ in
            photo.mapping { pixel in
                generator.next(upTo: 20) == 0 ? [generator.byte(), generator.byte(), generator.byte()] : pixel
            }
        },
        animation("Icon moving, transparent") { empty.drawing(face, x: 5 + $0 * 32, y: 100 + $0 % 4 * 12) },
        animation("Icon jumping, transparent") {
            empty.drawing(face, x: $0 % 2 * 325 + 5, y: $0 % 4 < 2 ? 5 : 230)
        },
        animation("Photo jumping, transparent") {
            empty.drawing(
                photo.cropped(x: $0 * 8, y: 0, width: 150, height: 120),
                x: $0 % 2 * 225 + 5,
                y: $0 % 4 < 2 ? 5 : 170
            )
        },
        animation("Shaking sticker, transparent") {
            TestImage(width: 540, height: 540) { _, _ in (0, 0, 0, 0) }
                .drawing(sticker, x: 14 + $0 % 3 * 4, y: 14 + $0 % 2 * 6)
        },
        animation("Nothing changes") { _ in screen },
    ]
}

extension TestImage {
    fileprivate func cropped(x: Int, y: Int, width: Int, height: Int) -> TestImage {
        var pixels: [UInt8] = []
        for row in y..<y + height {
            pixels += self.pixels[(row * self.width + x) * 4..<(row * self.width + x + width) * 4]
        }
        return TestImage(width: width, height: height, pixels: pixels)
    }

    /// Changes the color channels of every pixel.
    fileprivate func mapping(_ transform: ([UInt8]) -> [UInt8]) -> TestImage {
        var result = self
        for index in stride(from: 0, to: pixels.count, by: 4) {
            result.pixels.replaceSubrange(index..<index + 3, with: transform(Array(pixels[index..<index + 3])))
        }
        return result
    }

    /// Draws a translucent image over this one, inside its bounds.
    fileprivate func drawing(_ image: TestImage, x: Int, y: Int) -> TestImage {
        var result = self
        for row in 0..<image.height {
            for column in 0..<image.width {
                let source = (row * image.width + column) * 4
                let target = ((y + row) * width + x + column) * 4
                let alpha = Double(image.pixels[source + 3]) / 255
                let below = Double(pixels[target + 3]) / 255 * (1 - alpha)
                guard alpha + below > 0 else { continue }
                for channel in 0..<3 {
                    let sum = Double(image.pixels[source + channel]) * alpha + Double(pixels[target + channel]) * below
                    result.pixels[target + channel] = UInt8((sum / (alpha + below)).rounded())
                }
                result.pixels[target + 3] = UInt8(((alpha + below) * 255).rounded())
            }
        }
        return result
    }
}

/// Encodes random animations and checks that `WebPAnimDecoder` and this package's decoder render
/// each file to the encoded frames at the right times.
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
            var frames: [(image: TestImage, duration: Duration, options: WebPLosslessEncodingOptions)] = []
            var expected: [OracleFrame] = []
            var endTime = 0
            for _ in 0..<1 + generator.next(upTo: 8) {
                let duration = generator.next(upTo: 100_000)
                endTime += duration
                let options = WebPLosslessEncodingOptions(
                    effort: efforts[generator.next(upTo: efforts.count)].effort,
                    preservesTransparentColor: generator.next(upTo: 4) != 0
                )
                frames.append((image, .microseconds(duration), options))

                var shown = image.pixels
                if !options.preservesTransparentColor {
                    for index in stride(from: 0, to: shown.count, by: 4) where shown[index + 3] == 0 {
                        shown.replaceSubrange(index..<index + 4, with: [0, 0, 0, 0])
                    }
                }
                expected.append(OracleFrame(endTime: (endTime + 500) / 1000, hash: shown.withUnsafeBytes(fnv1a)))
                change(&image, &generator)
            }
            try writeAnimation(frames, to: file)
            frameCount += frames.count

            let decoded = try decodeAnimation(file)
            if try renderAnimation(file, oracle: oracle) != expected || decoded != expected {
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
