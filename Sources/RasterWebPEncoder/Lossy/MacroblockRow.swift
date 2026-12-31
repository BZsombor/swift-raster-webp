internal import RasterWebPCore

/// One row of macroblocks of the image, converted to YUV 4:2:0.
///
/// The image is padded to whole macroblocks by repeating its last column and row, as RFC 6386,
/// section 2, leaves to the encoder.
struct MacroblockRow {
    /// The number of 4x4 blocks in a macroblock: 16 for Y, then 4 for U and 4 for V.
    static var blocksPerMacroblock: Int { 24 }

    let columnCount: Int
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int
    private let format: WebPPixelFormat

    /// The 16 rows of pixels, as in ``ARGBImage``.
    private var pixels: [UInt32]

    /// The converted blocks of each macroblock.
    private(set) var blocks: [PixelBlock]

    /// Whether every pixel that was loaded so far is opaque.
    private(set) var isOpaque = true

    /// The color that hides under areas without a visible pixel.
    private var hiddenColor: UInt32 = 0x0080_8080

    private var pixelsPerRow: Int { columnCount &* 16 }

    init(width: Int, height: Int, bytesPerRow: Int, format: WebPPixelFormat) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.format = format
        columnCount = (width + 15) / 16
        pixels = [UInt32](repeating: 0, count: columnCount * 16 * 16)
        blocks = [PixelBlock](repeating: PixelBlock(repeating: 0), count: columnCount * Self.blocksPerMacroblock)
    }

    /// Loads a macroblock row and converts its luma, and its chroma unless `lumaOnly`.
    mutating func load(_ row: Int, from source: Span<UInt8>, lumaOnly: Bool = false) {
        if row == 0 {
            hiddenColor = 0x0080_8080
        }
        let firstRow = row * 16
        let rowCount = min(16, height - firstRow)
        let opaque = ARGBImage.load(
            source.extracting(droppingFirst: firstRow * bytesPerRow),
            into: &pixels,
            width: width,
            height: rowCount,
            bytesPerRow: bytesPerRow,
            format: format,
            pixelsPerRow: pixelsPerRow
        )
        pad(rowCount: rowCount)
        if opaque != 0xFF {
            isOpaque = false
            smoothHiddenColors()
        }
        convertLuma()
        if !lumaOnly {
            convertChroma()
        }
    }

    private mutating func pad(rowCount: Int) {
        let pixelsPerRow = pixelsPerRow
        let width = width
        pixels.withMutableElementSpan { pixels in
            if width < pixelsPerRow {
                for row in 0..<rowCount {
                    let last = pixels[row &* pixelsPerRow &+ width &- 1]
                    for column in width..<pixelsPerRow {
                        pixels[row &* pixelsPerRow &+ column] = last
                    }
                }
            }
            for index in (rowCount &* pixelsPerRow)..<(16 &* pixelsPerRow) {
                pixels[index] = pixels[index &- pixelsPerRow]
            }
        }
    }

    /// Replaces the color of fully transparent pixels, which nobody sees, with the average color
    /// of the visible ones around them, which takes few bits and does not bleed into them.
    private mutating func smoothHiddenColors() {
        let pixelsPerRow = pixelsPerRow
        var hiddenColor = hiddenColor
        pixels.withMutableElementSpan { pixels in
            for area in 0..<(4 * columnCount) {
                let corner = area / 2 * 8 + area % 2 * 8 * pixelsPerRow
                var red: UInt32 = 0
                var green: UInt32 = 0
                var blue: UInt32 = 0
                var count: UInt32 = 0
                for index in 0..<64 {
                    let pixel = pixels[corner &+ (index &>> 3) &* pixelsPerRow &+ index & 7]
                    if pixel >= 0x0100_0000 {
                        red &+= pixel &>> 16 & 0xFF
                        green &+= pixel &>> 8 & 0xFF
                        blue &+= pixel & 0xFF
                        count &+= 1
                    }
                }
                guard count < 64 else { continue }
                if count > 0 {
                    hiddenColor = (red / count) &<< 16 | (green / count) &<< 8 | blue / count
                }
                for index in 0..<64 {
                    let target = corner &+ (index &>> 3) &* pixelsPerRow &+ index & 7
                    if pixels[target] < 0x0100_0000 {
                        pixels[target] = hiddenColor
                    }
                }
            }
        }
        self.hiddenColor = hiddenColor
    }

    /// Converts to Y with the inverse of the decoder's conversion (ADR 0004), in fixed-point
    /// arithmetic with 16 fraction bits: `16.5 + (65.481 R + 128.553 G + 24.966 B) / 255`.
    private mutating func convertLuma() {
        let pixelsPerRow = pixelsPerRow
        pixels.withElementSpan { pixels in
            blocks.withMutableElementSpan { blocks in
                @inline(always) func luma(_ index: Int) -> PixelEdge {
                    let quad = SIMD4(pixels[index], pixels[index &+ 1], pixels[index &+ 2], pixels[index &+ 3])
                    let red = (quad &>> 16 & 0xFF) &* 16829
                    let green = (quad &>> 8 & 0xFF) &* 33039
                    let blue = (quad & 0xFF) &* 6416
                    return PixelEdge(truncatingIfNeeded: (red &+ green &+ blue &+ 1_081_344) &>> 16)
                }
                for column in 0..<columnCount {
                    for block in 0..<16 {
                        let origin = (block &>> 2) &* 4 &* pixelsPerRow &+ column &* 16 &+ (block & 3) &* 4
                        blocks[column &* Self.blocksPerMacroblock &+ block] = PixelBlock(
                            rows: luma(origin),
                            luma(origin &+ pixelsPerRow),
                            luma(origin &+ 2 &* pixelsPerRow),
                            luma(origin &+ 3 &* pixelsPerRow)
                        )
                    }
                }
            }
        }
    }

    /// Converts to U and V, each from the sum of 2x2 pixels, with 18 fraction bits:
    /// `128.5 + (-37.797 R - 74.203 G + 112 B) / 255` and `128.5 + (112 R - 93.786 G - 18.214 B) / 255`.
    private mutating func convertChroma() {
        let pixelsPerRow = pixelsPerRow
        pixels.withElementSpan { pixels in
            blocks.withMutableElementSpan { blocks in
                @inline(always) func sums(_ index: Int) -> (u: PixelEdge, v: PixelEdge) {
                    @inline(always) func quad(_ i: Int, _ mask: UInt32) -> SIMD4<UInt32> {
                        SIMD4(pixels[i], pixels[i &+ 2], pixels[i &+ 4], pixels[i &+ 6]) & mask
                    }
                    // Red and blue are added in one lane, 16 bits apart.
                    @inline(always) func sum(_ mask: UInt32) -> SIMD4<UInt32> {
                        quad(index, mask) &+ quad(index &+ 1, mask) &+ quad(index &+ pixelsPerRow, mask)
                            &+ quad(index &+ pixelsPerRow &+ 1, mask)
                    }
                    let redBlue = sum(0x00FF_00FF)
                    let red = SIMD4<Int32>(truncatingIfNeeded: redBlue &>> 16)
                    let green = SIMD4<Int32>(truncatingIfNeeded: sum(0x0000_FF00) &>> 8)
                    let blue = SIMD4<Int32>(truncatingIfNeeded: redBlue & 0xFFFF)
                    let u = blue &* 28784 &- red &* 9714 &- green &* 19070 &+ 33_685_504
                    let v = red &* 28784 &- green &* 24103 &- blue &* 4681 &+ 33_685_504
                    return (PixelEdge(truncatingIfNeeded: u &>> 18), PixelEdge(truncatingIfNeeded: v &>> 18))
                }
                for column in 0..<columnCount {
                    for block in 0..<4 {
                        let origin = (block &>> 1) &* 8 &* pixelsPerRow &+ column &* 16 &+ (block & 1) &* 8
                        let r0 = sums(origin)
                        let r1 = sums(origin &+ 2 &* pixelsPerRow)
                        let r2 = sums(origin &+ 4 &* pixelsPerRow)
                        let r3 = sums(origin &+ 6 &* pixelsPerRow)
                        let target = column &* Self.blocksPerMacroblock &+ 16 &+ block
                        blocks[target] = PixelBlock(rows: r0.u, r1.u, r2.u, r3.u)
                        blocks[target &+ 4] = PixelBlock(rows: r0.v, r1.v, r2.v, r3.v)
                    }
                }
            }
        }
    }
}
