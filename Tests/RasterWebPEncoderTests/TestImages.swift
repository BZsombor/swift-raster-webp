/// A small deterministic generator, so that failures reproduce on every platform.
struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E62D
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func next(below bound: Int) -> Int {
        // Keep 31 bits so that the value stays positive where `Int` is 32 bits wide.
        Int(truncatingIfNeeded: next() >> 33) % bound
    }

    mutating func byte() -> UInt8 {
        UInt8(truncatingIfNeeded: next())
    }
}

/// Images in RGBA order that exercise different parts of the encoder.
enum TestImage {
    /// A smooth image with an alpha ramp.
    static func gradient(width: Int, height: Int) -> [UInt8] {
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                pixels += [UInt8((x * 7) % 256), UInt8((y * 9) % 256), UInt8(((x + y) * 5) % 256), UInt8(x % 256)]
            }
        }
        return pixels
    }

    /// Random bytes in every channel.
    static func noise(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        return (0..<width * height * 4).map { _ in generator.byte() }
    }

    /// Pixels drawn from a few random colors, including fully transparent ones with color.
    static func palette(width: Int, height: Int, colorCount: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        let colors = (0..<colorCount).map { index in
            [generator.byte(), generator.byte(), generator.byte(), index == 0 ? 0 : generator.byte()]
        }
        return (0..<width * height).flatMap { _ in colors[generator.next(below: colorCount)] }
    }

    /// A smooth image whose red and blue follow green, with a little noise, like a photo.
    static func smooth(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let green = (x * 2 + y * 3 + generator.next(below: 3)) % 256
                let red = (green * 3 / 2 + generator.next(below: 4)) % 256
                let blue = (green / 2 + red / 4 + generator.next(below: 3)) % 256
                pixels += [UInt8(red), UInt8(green), UInt8(blue), 255]
            }
        }
        return pixels
    }

    /// A random 7 × 5 tile repeated over the image, with a few random pixels, so that copies
    /// come from the left, from above and from farther away.
    static func tiles(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        let tile = (0..<35).map { _ in [generator.byte(), generator.byte(), generator.byte(), generator.byte()] }
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                if generator.next(below: 50) == 0 {
                    pixels += [generator.byte(), generator.byte(), generator.byte(), 255]
                } else {
                    pixels += tile[(y % 5) * 7 + x % 7]
                }
            }
        }
        return pixels
    }

    /// Noise in red and blue above noise in green, so that the two halves are coded best with
    /// prefix codes of their own.
    static func regions(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        var pixels: [UInt8] = []
        for y in 0..<height {
            for _ in 0..<width {
                if y < height / 2 {
                    pixels += [generator.byte(), 0, generator.byte(), 255]
                } else {
                    pixels += [0, generator.byte(), 0, 255]
                }
            }
        }
        return pixels
    }

    /// An opaque disc with a soft edge, surrounded by fully transparent pixels of random color.
    static func icon(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var generator = SplitMix64(state: seed)
        var pixels: [UInt8] = []
        let radius = min(width, height) / 2
        for y in 0..<height {
            for x in 0..<width {
                let dx = x - width / 2
                let dy = y - height / 2
                let distance = dx * dx + dy * dy
                if distance <= (radius - 2) * (radius - 2) {
                    pixels += [UInt8(x * 3 % 256), UInt8(y * 3 % 256), 128, 255]
                } else if distance <= radius * radius {
                    pixels += [UInt8(x * 3 % 256), UInt8(y * 3 % 256), 128, 100]
                } else {
                    pixels += [generator.byte(), generator.byte(), generator.byte(), 0]
                }
            }
        }
        return pixels
    }

    /// One color everywhere.
    static func solid(width: Int, height: Int) -> [UInt8] {
        Array(repeating: [12, 34, 56, 255], count: width * height).flatMap { $0 }
    }
}
