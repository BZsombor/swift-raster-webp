/// The colors of an image with at most 256 of them, for the color indexing transform
/// (RFC 9649, section 4.4).
struct Palette {
    /// The largest number of colors that the transform can index.
    static var maximumCount: Int { 256 }

    /// The number of slots of the hash table, four times the largest number of colors.
    private static var slotBits: UInt32 { 10 }

    /// The colors in ascending order of their 32-bit values, so the delta-coded table is small.
    let colors: [UInt32]

    /// How often each slot's color occurs, or 0 for an empty slot.
    let counts: [UInt32]

    /// The color in each slot.
    private let keys: [UInt32]

    /// The index in `colors` of each slot's color.
    private let indexes: [UInt8]

    /// The slot of a color: its hash, then the next slots until the color or an empty slot.
    @inline(always)
    private static func slot(of color: UInt32, keys: Span<UInt32>, counts: Span<UInt32>) -> Int {
        var slot = Int(truncatingIfNeeded: (color &* 0x1E35_A7BD) &>> (32 &- slotBits))
        while counts[slot] != 0, keys[slot] != color {
            slot = (slot &+ 1) & ((1 &<< slotBits) &- 1)
        }
        return slot
    }

    /// Collects the colors of an image, or returns `nil` when it has more than 256.
    init?(_ pixels: Span<UInt32>) {
        let slotCount = 1 << Self.slotBits
        var keys = [UInt32](repeating: 0, count: slotCount)
        var counts = [UInt32](repeating: 0, count: slotCount)
        var colorCount = 0
        let tooMany = keys.withMutableElementSpan { keys in
            counts.withMutableElementSpan { counts in
                // Neighbors are often equal, so a run of one color looks up its slot once.
                var previous = pixels[0]
                var previousSlot = Self.slot(of: previous, keys: keys.span, counts: counts.span)
                keys[previousSlot] = previous
                colorCount = 1
                var run: UInt32 = 0
                var index = 0
                while index < pixels.count {
                    let pixel = pixels[index]
                    index &+= 1
                    if pixel == previous {
                        run &+= 1
                        continue
                    }
                    counts[previousSlot] &+= run
                    run = 1
                    previous = pixel
                    previousSlot = Self.slot(of: pixel, keys: keys.span, counts: counts.span)
                    if counts[previousSlot] == 0 {
                        colorCount &+= 1
                        if colorCount > Self.maximumCount {
                            return true
                        }
                        keys[previousSlot] = pixel
                    }
                }
                counts[previousSlot] &+= run
                return false
            }
        }
        guard !tooMany else { return nil }

        var colors: [UInt32] = []
        colors.reserveCapacity(colorCount)
        for slot in 0..<slotCount where counts[slot] != 0 {
            colors.append(keys[slot])
        }
        colors.sort()
        var indexes = [UInt8](repeating: 0, count: slotCount)
        keys.withElementSpan { keySpan in
            counts.withElementSpan { countSpan in
                for (index, color) in colors.enumerated() {
                    indexes[Self.slot(of: color, keys: keySpan, counts: countSpan)] = UInt8(truncatingIfNeeded: index)
                }
            }
        }
        self.colors = colors
        self.counts = counts
        self.keys = keys
        self.indexes = indexes
    }

    /// The number of bits by which the width shrinks when indexes are bundled: 8 pixels share
    /// one for 2 colors, 4 for up to 4 colors, and 2 for up to 16 colors.
    var widthBits: Int {
        colors.count <= 2 ? 3 : colors.count <= 4 ? 2 : colors.count <= 16 ? 1 : 0
    }

    /// The table as the transform stores it: each color minus the previous one, channel by channel.
    var deltas: [UInt32] {
        var previous: UInt32 = 0
        return colors.map { color in
            defer { previous = color }
            return Pixel.subtract(color, previous)
        }
    }

    /// Replaces every pixel with its color index in the green channel, bundling indexes as
    /// `widthBits` requires, and returns the width of the bundled image.
    ///
    /// Bundled rows are shorter, so they are written to the start of the buffer in scan-line
    /// order: a bundled pixel never lies after a pixel that is still to be read.
    func applyIndexing(to pixels: inout MutableSpan<UInt32>, width: Int, height: Int) -> Int {
        let widthBits = self.widthBits
        let packedWidth = (width &+ (1 &<< widthBits) &- 1) &>> widthBits
        let bitsPerIndex = UInt32(truncatingIfNeeded: 8 &>> widthBits)
        let perPixel = 1 &<< widthBits

        keys.withElementSpan { keys in
            counts.withElementSpan { counts in
                indexes.withElementSpan { indexes in
                    var previous = pixels[0]
                    var previousIndex = UInt32(indexes[Self.slot(of: previous, keys: keys, counts: counts)])
                    var output = 0
                    var row = 0
                    while row < height {
                        let rowStart = row &* width
                        var column = 0
                        while column < width {
                            var packed: UInt32 = 0
                            var shift: UInt32 = 0
                            let end = min(column &+ perPixel, width)
                            while column < end {
                                let pixel = pixels[rowStart &+ column]
                                if pixel != previous {
                                    previous = pixel
                                    previousIndex = UInt32(indexes[Self.slot(of: pixel, keys: keys, counts: counts)])
                                }
                                packed |= previousIndex &<< shift
                                shift &+= bitsPerIndex
                                column &+= 1
                            }
                            pixels[output] = 0xFF00_0000 | packed &<< 8
                            output &+= 1
                        }
                        row &+= 1
                    }
                }
            }
        }
        return packedWidth
    }
}
