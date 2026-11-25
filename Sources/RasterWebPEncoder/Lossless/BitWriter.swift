/// Writes values of up to 32 bits, least significant bit first, as VP8L reads them
/// (RFC 9649, section 3.1).
///
/// Bits gather in a 64-bit accumulator, which is emptied 32 bits at a time.
struct BitWriter: ~Copyable {
    private(set) var bytes: [UInt8]
    private var accumulator: UInt64 = 0
    private var bitCount = 0

    /// Creates a writer that appends to `bytes`.
    init(appendingTo bytes: consuming [UInt8]) {
        self.bytes = bytes
    }

    /// Writes the low `count` bits of `value`, which must be zero above them.
    @inline(always)
    mutating func write(_ value: UInt32, count: Int) {
        accumulator |= UInt64(value) &<< UInt64(truncatingIfNeeded: bitCount)
        bitCount &+= count
        if bitCount >= 32 {
            let word = UInt32(truncatingIfNeeded: accumulator)
            bytes.append(UInt8(truncatingIfNeeded: word))
            bytes.append(UInt8(truncatingIfNeeded: word &>> 8))
            bytes.append(UInt8(truncatingIfNeeded: word &>> 16))
            bytes.append(UInt8(truncatingIfNeeded: word &>> 24))
            accumulator &>>= 32
            bitCount &-= 32
        }
    }

    /// Writes the remaining bits, padded with zeros to a whole byte, and returns all bytes.
    consuming func finish() -> [UInt8] {
        while bitCount > 0 {
            bytes.append(UInt8(truncatingIfNeeded: accumulator))
            accumulator &>>= 8
            bitCount -= min(bitCount, 8)
        }
        return bytes
    }
}
