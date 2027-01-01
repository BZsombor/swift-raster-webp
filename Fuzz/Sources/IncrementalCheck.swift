import RasterWebPCore
import RasterWebPDecoder

/// Decodes a file at once and in parts, and stops the fuzzer if the results differ.
///
/// - Parameter cuts: Where the parts end, as 256ths of the file.
func checkIncrementalDecoding(_ bytes: Span<UInt8>, cuts: [UInt8], options: WebPDecodingOptions) {
    let complete = Result { () throws(WebPError) in try WebPDecoder.decode(bytes, options: options) }
    var decoder = WebPIncrementalDecoder(options: options)
    var failure: WebPError?
    do throws(WebPError) {
        for end in cuts.sorted().map({ bytes.count * Int($0) / 256 }) + [bytes.count] {
            let previousRowCount = decoder.decodedRowCount
            try decoder.update(bytes.extracting(..<end))
            precondition(decoder.decodedRowCount >= previousRowCount)
            if let partial = decoder.image(), case .success(let image) = complete {
                let finished = decoder.decodedRowCount * image.bytesPerRow
                precondition(partial.pixels[..<finished] == image.pixels[..<finished])
            }
        }
    } catch {
        failure = error
    }

    switch complete {
    case .success(let image):
        precondition(failure == nil && decoder.image() == image)
    case .failure(let error):
        // A file that ends before the size in its header is still arriving.
        guard bytes.count >= 12, declaredCount(bytes) <= bytes.count else {
            break
        }
        guard let failure else {
            preconditionFailure("Only decoding at once failed: \(error)")
        }
        // Decoding in parts needs more memory. It also shows the first frame of an animation
        // before it reads the others, so it can find another error first.
        let isAnimated = bytes.count > 20 && bytes[15] == UInt8(ascii: "X") && bytes[20] & 0x02 != 0
        precondition(failure.kind == error.kind || failure.kind == .limitExceeded || isAnimated)
    }
}

/// The size of the file according to its RIFF header.
private func declaredCount(_ bytes: Span<UInt8>) -> Int {
    (0..<4).reduce(8) { $0 + Int(bytes[4 + $1]) << (8 * $1) }
}
