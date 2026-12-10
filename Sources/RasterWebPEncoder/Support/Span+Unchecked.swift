// Unchecked access for the encoder's hottest loops, where bounds checks cost about a fifth of
// the time. Each loop that uses it proves that its indices are in range before it starts, and
// docs/unsafe-audit.md lists every one with its invariant. Swift 6.3 requires the outer `unsafe`
// markers below, while Swift 6.4 reports them as unnecessary.

extension Span where Element: BitwiseCopyable {
    /// Calls `body` with the memory of the span, which stays valid during the call.
    @inline(always)
    func withUnchecked<Result>(_ body: (UnsafeBufferPointer<Element>) -> Result) -> Result {
        #if compiler(>=6.4)
            withUnsafeBufferPointer { buffer in unsafe body(buffer) }
        #else
            unsafe withUnsafeBufferPointer { buffer in unsafe body(buffer) }
        #endif
    }
}

extension MutableSpan where Element: BitwiseCopyable {
    /// Calls `body` with the memory of the span, which stays valid during the call.
    @inline(always)
    mutating func withUnchecked<Result>(_ body: (UnsafeMutableBufferPointer<Element>) -> Result) -> Result {
        #if compiler(>=6.4)
            withUnsafeMutableBufferPointer { buffer in unsafe body(buffer) }
        #else
            unsafe withUnsafeMutableBufferPointer { buffer in unsafe body(buffer) }
        #endif
    }
}
