/// Writes the boolean entropy coding of RFC 6386, section 7.
///
/// The coded value is `low` out of an interval that narrows with every boolean. Its upper bits
/// are settled except for a carry, so they gather in a 64-bit register and move to the output
/// several bytes at a time.
struct BoolEncoder: ~Copyable {
    private var bytes: [UInt8]

    /// The lower end of the interval: `bitCount` settled bits above the 8 bits of the window.
    private var low: UInt64 = 0
    private var bitCount = 0

    /// The width of the interval, from 128 to 255 between two booleans.
    private var range: UInt32 = 255

    /// Creates an encoder that appends to `bytes`.
    init(appendingTo bytes: consuming [UInt8]) {
        self.bytes = bytes
    }

    /// Writes one boolean whose probability of being `false` is `probability / 256`.
    @inline(always)
    mutating func write(_ bit: Bool, probability: UInt32) {
        let split = 1 &+ ((range &- 1) &* probability) &>> 8
        if bit {
            low &+= UInt64(split)
            range &-= split
        } else {
            range = split
        }
        let shift = range.leadingZeroBitCount &- 24
        range &<<= UInt32(truncatingIfNeeded: shift)
        low &<<= UInt64(truncatingIfNeeded: shift)
        bitCount &+= shift
        if bitCount >= 40 {
            moveSettledBytes(bitCount &>> 3)
        }
    }

    /// Writes an unsigned number of `count` bits, most significant bit first.
    mutating func write(_ value: Int, count: Int) {
        for shift in stride(from: count - 1, through: 0, by: -1) {
            write(value >> shift & 1 == 1, probability: 128)
        }
    }

    /// Writes a flag that is set, then a magnitude of `count` bits and a sign flag.
    mutating func writeOptional(_ value: Int, count: Int) {
        write(true, probability: 128)
        write(abs(value), count: count)
        write(value < 0, probability: 128)
    }

    /// Writes the remaining bits and returns all bytes.
    consuming func finish() -> [UInt8] {
        // The window follows the settled bits, padded to a whole byte.
        let padding = (8 - bitCount & 7) & 7
        low <<= UInt64(padding + 8)
        bitCount += padding + 8
        moveSettledBytes(bitCount / 8)
        return bytes
    }

    @inline(never)
    private mutating func moveSettledBytes(_ count: Int) {
        let remainingBits = UInt64(bitCount &- 8 &* count &+ 8)
        let settled = low &>> remainingBits
        low &= 1 &<< remainingBits &- 1
        bitCount &-= 8 &* count
        if settled &>> UInt64(8 &* count) != 0 {
            // A carry goes through every 255. The interval stays within the coded value's first
            // byte, so it never reaches the bytes before this encoder's.
            var index = bytes.count - 1
            while bytes[index] == 255 {
                bytes[index] = 0
                index -= 1
            }
            bytes[index] += 1
        }
        for index in stride(from: count - 1, through: 0, by: -1) {
            bytes.append(UInt8(truncatingIfNeeded: settled &>> UInt64(8 &* index)))
        }
    }
}
