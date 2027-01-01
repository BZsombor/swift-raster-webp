/// A rectangle of the canvas, in pixels.
struct FrameArea: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var pixelCount: Int { width &* height }

    /// The columns of the area in one row of the canvas, which are none above and below it.
    @inline(always)
    func columns(inRow row: Int) -> Range<Int> {
        y <= row && row < y &+ height ? x..<(x &+ width) : 0..<0
    }

    /// The smallest area that covers both.
    func union(_ other: FrameArea) -> FrameArea {
        let (left, top) = (min(x, other.x), min(y, other.y))
        return FrameArea(
            x: left,
            y: top,
            width: max(x &+ width, other.x &+ other.width) &- left,
            height: max(y &+ height, other.y &+ other.height) &- top
        )
    }
}

/// What a frame changes on the canvas that it is drawn on.
struct FrameDifference {
    /// The smallest area with every changed pixel that starts at even coordinates, as an `ANMF`
    /// chunk stores them, or a single pixel if nothing changes.
    let area: FrameArea

    /// Whether blending the area gives the frame while its unchanged pixels are transparent.
    ///
    /// Every changed pixel must be opaque: blending an opaque or a transparent pixel is exact in
    /// every decoder, while a translucent one is rounded.
    let canBlend: Bool

    /// Compares a frame with a canvas of the same size, on which `cleared` is transparent.
    ///
    /// The rest of `inexact` counts as changed, because a decoder shows it with loss.
    init(
        of frame: Span<UInt32>,
        from canvas: Span<UInt32>,
        width: Int,
        clearing cleared: FrameArea?,
        inexact: FrameArea?
    ) {
        let height = frame.count / width
        var (left, right, top, bottom) = (width, 0, height, 0)
        var changedCount = 0
        var changedPixels = UInt32.max
        for row in 0..<height {
            let start = row &* width
            let clearedColumns = cleared?.columns(inRow: row) ?? 0..<0
            let inexactColumns = inexact?.columns(inRow: row) ?? 0..<0
            for column in 0..<width {
                let pixel = frame[start &+ column]
                let isCleared = clearedColumns.contains(column)
                guard
                    pixel != (isCleared ? 0 : canvas[start &+ column])
                        || inexactColumns.contains(column) && !isCleared
                else { continue }
                changedCount &+= 1
                changedPixels &= pixel
                left = min(left, column)
                right = max(right, column &+ 1)
                top = min(top, row)
                bottom = row &+ 1
            }
        }

        if changedCount == 0 {
            area = FrameArea(x: 0, y: 0, width: 1, height: 1)
        } else {
            let (x, y) = (left & ~1, top & ~1)
            area = FrameArea(x: x, y: y, width: right &- x, height: bottom &- y)
        }
        canBlend = changedCount < area.pixelCount && changedPixels >= 0xFF00_0000
    }
}

extension ARGBImage {
    /// Makes the pixels that a frame does not change transparent. The image holds the `area` of
    /// the frame, `cleared` is transparent on the canvas, and the rest of `inexact` counts as
    /// changed.
    mutating func clearUnchangedPixels(
        of area: FrameArea,
        on canvas: Span<UInt32>,
        canvasWidth: Int,
        clearing cleared: FrameArea?,
        inexact: FrameArea?
    ) {
        hasAlpha = true
        pixels.withMutableElementSpan { pixels in
            var index = 0
            for row in area.y..<(area.y &+ area.height) {
                let start = row &* canvasWidth
                let clearedColumns = cleared?.columns(inRow: row) ?? 0..<0
                let inexactColumns = inexact?.columns(inRow: row) ?? 0..<0
                for column in area.columns(inRow: row) {
                    let isCleared = clearedColumns.contains(column)
                    if pixels[index] == (isCleared ? 0 : canvas[start &+ column]),
                        isCleared || !inexactColumns.contains(column)
                    {
                        pixels[index] = 0
                    }
                    index &+= 1
                }
            }
        }
    }
}
