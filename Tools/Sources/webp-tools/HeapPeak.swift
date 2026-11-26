import Foundation
import HeapStatistics

/// Measures the largest growth of the heap while some code runs.
///
/// A thread samples the bytes that the heap holds every 100 microseconds. Resident memory
/// would also count memory that the allocator keeps after it is freed, such as that of the
/// input file, and would hide the encoder's own memory behind it.
final class HeapPeak: @unchecked Sendable {
    private let lock = NSLock()
    private var sampling = true
    private var peak: Int

    private init(base: Int) {
        peak = base
    }

    /// Runs `body` and returns its result with the peak growth of the heap in bytes.
    static func measure<Result>(_ body: () throws -> Result) rethrows -> (result: Result, growth: Int) {
        let base = heapInUse()
        let sampler = HeapPeak(base: base)
        let thread = Thread {
            while sampler.lock.withLock({ sampler.sampling }) {
                let value = heapInUse()
                sampler.lock.withLock { sampler.peak = max(sampler.peak, value) }
                usleep(100)
            }
        }
        thread.start()
        let result = try body()
        let end = heapInUse()
        let peak = sampler.lock.withLock {
            sampler.sampling = false
            return max(sampler.peak, end)
        }
        return (result, peak - base)
    }

    /// The bytes that the heap holds now.
    private static func heapInUse() -> Int {
        Int(heap_bytes_in_use())
    }
}
