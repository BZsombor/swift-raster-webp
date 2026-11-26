/// The pixel arithmetic of the VP8L transforms (RFC 9649, section 4), for the forward transforms.
///
/// The decoder has its own copy of these formulas, because calls across modules are not inlined
/// into its hot loops (ADR 0001). The round-trip tests decode every file that the encoder writes,
/// so the two copies cannot drift apart unnoticed.
enum Pixel {
    /// Adds two pixels channel by channel, modulo 256.
    @inline(always)
    static func add(_ a: UInt32, _ b: UInt32) -> UInt32 {
        let alphaGreen = (a & 0xFF00_FF00) &+ (b & 0xFF00_FF00)
        let redBlue = (a & 0x00FF_00FF) &+ (b & 0x00FF_00FF)
        return (alphaGreen & 0xFF00_FF00) | (redBlue & 0x00FF_00FF)
    }

    /// Subtracts `b` from `a` channel by channel, modulo 256.
    ///
    /// The channels between the ones being subtracted are set to 255 first, so a borrow stops
    /// there and never reaches the next channel.
    @inline(always)
    static func subtract(_ a: UInt32, _ b: UInt32) -> UInt32 {
        let alphaGreen = (a | 0x00FF_00FF) &- (b & 0xFF00_FF00)
        let redBlue = (a | 0xFF00_FF00) &- (b & 0x00FF_00FF)
        return (alphaGreen & 0xFF00_FF00) | (redBlue & 0x00FF_00FF)
    }

    /// Averages two pixels channel by channel, rounding down.
    @inline(always)
    static func average(_ a: UInt32, _ b: UInt32) -> UInt32 {
        (((a ^ b) & 0xFEFE_FEFE) &>> 1) &+ (a & b)
    }

    /// Returns one channel of a pixel as a signed value.
    @inline(always)
    private static func channel(_ pixel: UInt32, _ shift: UInt32) -> Int32 {
        Int32(truncatingIfNeeded: (pixel &>> shift) & 0xFF)
    }

    /// Limits a value to the range of a channel and moves it to its position in a pixel.
    @inline(always)
    private static func clamped(_ value: Int32, _ shift: UInt32) -> UInt32 {
        UInt32(truncatingIfNeeded: min(max(value, 0), 255)) &<< shift
    }

    /// Returns the left or the top pixel, whichever is closer to the gradient `left + top - topLeft`.
    @inline(always)
    static func select(left: UInt32, top: UInt32, topLeft: UInt32) -> UInt32 {
        // The distance of the gradient to `left` is |top - topLeft|, and to `top` it is
        // |left - topLeft|, summed over the channels.
        @inline(always) func distance(_ a: UInt32, _ b: UInt32, _ shift: UInt32) -> Int32 {
            abs(channel(a, shift) &- channel(b, shift))
        }
        let leftDistance =
            distance(top, topLeft, 0) &+ distance(top, topLeft, 8)
            &+ distance(top, topLeft, 16) &+ distance(top, topLeft, 24)
        let topDistance =
            distance(left, topLeft, 0) &+ distance(left, topLeft, 8)
            &+ distance(left, topLeft, 16) &+ distance(left, topLeft, 24)
        return leftDistance < topDistance ? left : top
    }

    /// Clamps `a + b - c` in every channel.
    @inline(always)
    static func clampAddSubtractFull(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> UInt32 {
        @inline(always) func value(_ shift: UInt32) -> UInt32 {
            clamped(channel(a, shift) &+ channel(b, shift) &- channel(c, shift), shift)
        }
        return value(0) | value(8) | value(16) | value(24)
    }

    /// Clamps `a + (a - b) / 2` in every channel, where the division rounds toward zero.
    @inline(always)
    static func clampAddSubtractHalf(_ a: UInt32, _ b: UInt32) -> UInt32 {
        @inline(always) func value(_ shift: UInt32) -> UInt32 {
            let x = channel(a, shift)
            return clamped(x &+ (x &- channel(b, shift)) / 2, shift)
        }
        return value(0) | value(8) | value(16) | value(24)
    }

    /// Returns the prediction of a predictor mode from 0 to 13 (RFC 9649, section 4.1).
    @inline(always)
    static func predict(mode: UInt32, left: UInt32, top: UInt32, topRight: UInt32, topLeft: UInt32) -> UInt32 {
        switch mode {
        case 1: left
        case 2: top
        case 3: topRight
        case 4: topLeft
        case 5: average(average(left, topRight), top)
        case 6: average(left, topLeft)
        case 7: average(left, top)
        case 8: average(topLeft, top)
        case 9: average(top, topRight)
        case 10: average(average(left, topLeft), average(top, topRight))
        case 11: select(left: left, top: top, topLeft: topLeft)
        case 12: clampAddSubtractFull(left, top, topLeft)
        case 13: clampAddSubtractHalf(average(left, top), topLeft)
        default: 0xFF00_0000
        }
    }

    /// The color transform's delta for a signed multiplier and a channel (RFC 9649, section 4.2).
    @inline(always)
    static func colorDelta(_ multiplier: Int32, _ channel: UInt32) -> Int32 {
        (multiplier &* Int32(Int8(truncatingIfNeeded: channel))) &>> 5
    }
}
