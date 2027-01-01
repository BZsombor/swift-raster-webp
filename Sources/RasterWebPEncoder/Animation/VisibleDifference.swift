internal import RasterWebPCore

/// What a lossy frame changes on the canvas so that it can be seen, in cells of 8x8 pixels.
///
/// The noise of a camera changes nearly every pixel of every frame. Storing it again would make
/// files many times larger, so changes below the encoder's own error are left out. The canvas has
/// the pixels that were last stored, before their loss: small changes that go on for many frames
/// add up until they are stored.
struct VisibleDifference {
    /// The smallest area with every changed cell, or `nil` if no cell changes.
    let area: FrameArea?

    /// Whether the unchanged cells of the area are stored as transparent, so that the canvas shows
    /// through. Otherwise the area replaces the canvas.
    let blends: Bool

    private let isChanged: [Bool]
    private let cellsPerRow: Int

    /// Compares a frame with a canvas of the same size, on which `cleared` is transparent.
    ///
    /// - Parameter limit: The mean squared error of a cell that is not a change yet.
    init(
        of frame: Span<UInt32>,
        from canvas: Span<UInt32>,
        width: Int,
        clearing cleared: FrameArea?,
        limit: Int
    ) {
        let height = frame.count / width
        cellsPerRow = (width + 7) / 8
        var isChanged = [Bool](repeating: false, count: cellsPerRow * ((height + 7) / 8))
        var area: FrameArea?
        var changedCount = 0
        var changedPixels = UInt32.max
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                let cell = FrameArea(x: x, y: y, width: min(8, width - x), height: min(8, height - y))
                guard
                    let pixels = Self.change(
                        in: cell,
                        of: frame,
                        from: canvas,
                        width: width,
                        clearing: cleared,
                        limit: limit
                    )
                else { continue }
                isChanged[y / 8 * cellsPerRow + x / 8] = true
                area = area?.union(cell) ?? cell
                changedCount += cell.pixelCount
                changedPixels &= pixels
            }
        }
        self.isChanged = isChanged
        self.area = area
        // Blending is only exact for opaque and transparent pixels. It pays off when it saves
        // enough pixels, because the borders of the cells have a cost too.
        blends = changedPixels >= 0xFF00_0000 && changedCount <= (area?.pixelCount ?? 0) / 4 * 3
    }

    /// Whether the frame stores a pixel, which is inside the area.
    @inline(always)
    func stores(row: Int, column: Int) -> Bool {
        !blends || isChanged[row / 8 &* cellsPerRow &+ column / 8]
    }

    /// Returns the bitwise AND of the pixels of a cell, or `nil` if its change cannot be seen.
    ///
    /// Noise has no direction, so its mean is close to zero. A change of the mean, like a faint
    /// highlight, is seen much earlier than noise, and has a limit of its own.
    @inline(always)
    private static func change(
        in cell: FrameArea,
        of frame: Span<UInt32>,
        from canvas: Span<UInt32>,
        width: Int,
        clearing cleared: FrameArea?,
        limit: Int
    ) -> UInt32? {
        var combined = UInt32.max
        var alphaChanges = false
        var (red, green, blue, squares) = (0, 0, 0, 0)
        for row in cell.y..<(cell.y &+ cell.height) {
            let clearedColumns = cleared?.columns(inRow: row) ?? 0..<0
            for column in cell.x..<(cell.x &+ cell.width) {
                let index = row &* width &+ column
                let new = frame[index]
                let old = clearedColumns.contains(column) ? 0 : canvas[index]
                combined &= new
                // The color of transparent pixels cannot be seen.
                guard new != old, new | old >= 0x0100_0000 else { continue }
                if (new ^ old) >= 0x0100_0000 {
                    alphaChanges = true
                }
                let redChange = Int(new &>> 16 & 0xFF) &- Int(old &>> 16 & 0xFF)
                let greenChange = Int(new &>> 8 & 0xFF) &- Int(old &>> 8 & 0xFF)
                let blueChange = Int(new & 0xFF) &- Int(old & 0xFF)
                red &+= redChange
                green &+= greenChange
                blue &+= blueChange
                squares &+=
                    redChange &* redChange &+ greenChange &* greenChange &+ blueChange &* blueChange
            }
        }
        // The mean may change by half the error, and by 2 at most.
        let mean = max(abs(red), abs(green), abs(blue))
        let count = cell.pixelCount
        let isVisible =
            alphaChanges || squares > 3 &* count &* limit
            || 4 &* mean &* mean > min(limit, 16) &* count &* count
        return isVisible ? combined : nil
    }
}
