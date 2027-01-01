import Foundation
import RasterWebP

/// Makes animations of ten frames with different kinds of changes.
func makeAnimations(corpus: URL) throws -> [(name: String, frames: [TestImage])] {
    func load(_ path: String) throws -> TestImage { try TestImage(decoding: corpus.appendingPathComponent(path)) }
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

/// Makes animations of ten frames that lossy compression has to handle well: video, and changes
/// that are small but meant to be seen.
func makeLossyAnimations(corpus: URL) throws -> [(name: String, frames: [TestImage])] {
    let photo = try TestImage(decoding: corpus.appendingPathComponent("photo_kodak/kodim05.webp"))
    let other = try TestImage(decoding: corpus.appendingPathComponent("photo_kodak/kodim15.webp"))
    var generator = SplitMix64(state: 5)

    /// Ten frames of 400x300 opaque pixels, whose channels are functions of the frame and position.
    func video(_ name: String, _ value: (Int, Int, Int, Int) -> Int) -> (String, [TestImage]) {
        let frames = (0..<10).map { frame in
            TestImage(width: 400, height: 300) { x, y in
                func channel(_ index: Int) -> UInt8 { UInt8(clamping: value(frame, x, y, index)) }
                return (channel(0), channel(1), channel(2), 255)
            }
        }
        return (name, frames)
    }
    /// A disc from another photo that moves over the photo.
    func disc(_ frame: Int, _ x: Int, _ y: Int, _ channel: Int) -> Int {
        let left = x - 40 - frame * 20
        guard left * left + (y - 150) * (y - 150) < 900 else { return photo.value(x, y, channel) }
        return other.value(x - frame * 20 + 100, y + 60, channel)
    }
    /// Noise with a normal distribution, from the sum of uniform numbers.
    func noise(_ deviation: Double) -> Double {
        ((0..<12).reduce(0.0) { sum, _ in sum + Double(generator.next(upTo: 1000)) / 1000 } - 6) * deviation
    }

    var animations = [
        // A slow zoom with movement by parts of a pixel.
        video("Handheld camera") { frame, x, y, channel in
            let scale = 1 - Double(frame) * 0.004
            let left = 40 + Double(frame) * 0.7 + Double(x) * scale
            let top = 30 + sin(Double(frame)) * 0.8 + Double(y) * scale
            let (column, row) = (Int(left), Int(top))
            let (u, v) = (left - Double(column), top - Double(row))
            func between(_ row: Int) -> Double {
                Double(photo.value(column, row, channel)) * (1 - u) + Double(photo.value(column + 1, row, channel)) * u
            }
            return Int(between(row) * (1 - v) + between(row + 1) * v) + generator.next(upTo: 5) - 2
        },
        video("Crossfade") { frame, x, y, channel in
            (photo.value(x, y, channel) * (9 - frame) + other.value(x, y, channel) * frame) / 9
        },
        video("Slow brightening") { frame, x, y, channel in photo.value(x, y, channel) + frame },
        video("Object, uniform noise of 2") { disc($0, $1, $2, $3) + generator.next(upTo: 5) - 2 },
    ]
    for deviation in [1.5, 3, 5] {
        animations.append(
            video("Object, normal noise of \(deviation)") { Int(Double(disc($0, $1, $2, $3)) + noise(deviation)) }
        )
    }

    guard let screen = try makeAnimations(corpus: corpus).last?.frames[0] else { return animations }
    func drawing(_ name: String, _ change: (Int, inout TestImage) -> Void) -> (String, [TestImage]) {
        let frames = (0..<10).map { frame in
            var image = screen
            change(frame, &image)
            return image
        }
        return (name, frames)
    }
    animations.append(
        drawing("Typing") { frame, image in
            for letter in 0...frame {
                image.change(x: 60 + letter * 9, y: 200, width: 6, height: 12) { x, y, value in
                    (x * 7 + y * 3 + letter) % 5 < 2 ? 30 : value
                }
            }
        }
    )
    animations.append(
        drawing("Faint highlight of 5 levels") { frame, image in
            image.change(x: 100, y: 20 + frame * 30, width: 400, height: 28) { $2 - 5 }
        }
    )
    return animations
}

extension TestImage {
    init(decoding file: URL) throws {
        let image = try WebPDecoder.decode([UInt8](try Data(contentsOf: file)))
        self.init(width: image.width, height: image.height, pixels: image.pixels)
    }

    fileprivate func value(_ x: Int, _ y: Int, _ channel: Int) -> Int { Int(pixels[(y * width + x) * 4 + channel]) }

    /// Changes the color channels in a rectangle.
    fileprivate mutating func change(
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        _ transform: (Int, Int, Int) -> Int
    ) {
        for row in y..<y + height {
            for column in x..<x + width {
                for channel in 0..<3 {
                    pixels[(row * self.width + column) * 4 + channel] = UInt8(
                        clamping: transform(column, row, value(column, row, channel))
                    )
                }
            }
        }
    }

    func cropped(x: Int, y: Int, width: Int, height: Int) -> TestImage {
        var pixels: [UInt8] = []
        for row in y..<y + height {
            pixels += self.pixels[(row * self.width + x) * 4..<(row * self.width + x + width) * 4]
        }
        return TestImage(width: width, height: height, pixels: pixels)
    }

    /// Changes the color channels of every pixel.
    func mapping(_ transform: ([UInt8]) -> [UInt8]) -> TestImage {
        var result = self
        for index in stride(from: 0, to: pixels.count, by: 4) {
            result.pixels.replaceSubrange(index..<index + 3, with: transform(Array(pixels[index..<index + 3])))
        }
        return result
    }

    /// Draws a translucent image over this one, inside its bounds.
    func drawing(_ image: TestImage, x: Int, y: Int) -> TestImage {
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
