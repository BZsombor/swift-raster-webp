/// The encoder and the decoder each have helpers of these names. Tests that import the internals
/// of both use these versions, which the compiler prefers because they are more specific.
extension Array where Element: FixedWidthInteger & BitwiseCopyable {
    func withElementSpan<Result, Failure: Error>(
        _ body: (Span<Element>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try withUnsafeBufferPointer { buffer throws(Failure) in try unsafe body(buffer.span) }
    }

    mutating func withMutableElementSpan<Result, Failure: Error>(
        _ body: (inout MutableSpan<Element>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try withUnsafeMutableBufferPointer { buffer throws(Failure) in
            var span = unsafe buffer.mutableSpan
            return try body(&span)
        }
    }
}
