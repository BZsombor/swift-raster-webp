/// Writes values of up to 32 bits, least significant bit first, as VP8L reads them
/// (RFC 9649, section 3.1).
///
/// Bits gather in a 64-bit accumulator, which is emptied 32 bits at a time.
struct BitWriter: ~Copyable {
    private(set) var bytes: [UInt8]
    private var accumulator: UInt64 = 0
    private var bitCount = 0

    /// Whether the bytes are only counted, not kept.
    private let counts: Bool
    private var countedBytes = 0

    /// The bytes that the caller appends after the bitstream, which ``reserve(bits:)`` makes
    /// room for too.
    private let trailerByteCount: Int

    /// Creates a writer that appends to `bytes`, with room for `trailerByteCount` more bytes
    /// after the bitstream.
    init(appendingTo bytes: consuming [UInt8], trailerByteCount: Int = 0) {
        self.bytes = bytes
        self.trailerByteCount = trailerByteCount
        counts = false
    }

    /// Creates a writer that only counts the bytes it would write, to measure a choice without
    /// the memory of its output.
    init(counting: Void) {
        bytes = []
        trailerByteCount = 0
        counts = true
    }

    /// Makes room for `bitCount` more bits, a few bytes more and the trailer, so that the bytes
    /// of a large image are written without growing the buffer step by step.
    mutating func reserve(bits bitCount: Int) {
        guard !counts else { return }
        bytes.reserveCapacity(bytes.count &+ (bitCount &+ 7) &>> 3 &+ 16 &+ trailerByteCount)
    }

    /// The number of bytes written so far, the last partial byte included.
    var byteCount: Int {
        (counts ? countedBytes : bytes.count) &+ (bitCount &+ 7) &>> 3
    }

    /// Writes the low `count` bits of `value`, which must be zero above them.
    @inline(always)
    mutating func write(_ value: UInt32, count: Int) {
        accumulator |= UInt64(value) &<< UInt64(truncatingIfNeeded: bitCount)
        bitCount &+= count
        if bitCount >= 32 {
            if counts {
                countedBytes &+= 4
                accumulator &>>= 32
                bitCount &-= 32
                return
            }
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
