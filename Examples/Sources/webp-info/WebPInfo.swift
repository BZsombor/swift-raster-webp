import Foundation
import RasterWebPDecoder

/// Prints the properties of WebP files.
@main
struct WebPInfo {
    static func main() {
        var paths = Array(CommandLine.arguments.dropFirst())
        let decodesPixels = paths.first == "--decode"
        if decodesPixels {
            paths.removeFirst()
        }
        guard !paths.isEmpty else {
            printError("Usage: webp-info [--decode] <file.webp> ...")
            exit(2)
        }

        var hasFailed = false
        for path in paths {
            do {
                // An animation decoder keeps the file between its frames, so it needs an array.
                let bytes = try [UInt8](Data(contentsOf: URL(filePath: path)))
                try printProperties(of: bytes, path: path)
                if decodesPixels {
                    try decodeFrames(of: bytes)
                }
            } catch let error as WebPError {
                // `localizedDescription` would only return a generic text for this error.
                printError("\(path): \(error)")
                hasFailed = true
            } catch {
                printError("\(path): \(error.localizedDescription)")
                hasFailed = true
            }
        }
        exit(hasFailed ? 1 : 0)
    }

    /// Prints what the file contains, without decoding pixels.
    private static func printProperties(of bytes: [UInt8], path: String) throws(WebPError) {
        let info = try WebPImageInfo(parsing: bytes)
        print("\(path):")
        print("  Size:        \(info.width) × \(info.height)")
        print("  Compression: \(info.compression)")
        print("  Alpha:       \(info.hasAlpha ? "yes" : "no")")

        let metadata = try WebPMetadata(parsing: bytes)
        for (name, payload) in [("ICC profile", metadata.iccProfile), ("EXIF", metadata.exif), ("XMP", metadata.xmp)] {
            if let payload {
                print("  \((name + ":").padding(toLength: 12, withPad: " ", startingAt: 0)) \(payload.count) bytes")
            }
        }

        if let animation = info.animation {
            let repetition = animation.loopCount == 0 ? "forever" : "\(animation.loopCount)"
            print("  Animation:   frames: \(animation.frameCount), plays: \(repetition)")

            for (index, frame) in try WebPAnimationDecoder(bytes).frames.enumerated() {
                print(
                    "    \(index): \(frame.width) × \(frame.height) at (\(frame.x), \(frame.y)),",
                    "\(frame.duration), \(frame.compression), \(frame.blending), \(frame.disposal)"
                )
            }
        }
    }

    /// Decodes every frame, which finds damage that the structure of the file does not show.
    private static func decodeFrames(of bytes: [UInt8]) throws(WebPError) {
        // Files from the command line can come from anywhere, so limit what they can use.
        let limits = WebPDecodingLimits(maximumPixelCount: 100_000_000, maximumMemoryByteCount: 1 << 30)
        var decoder = try WebPAnimationDecoder(bytes, options: WebPDecodingOptions(limits: limits))

        var frameCount = 0
        let clock = ContinuousClock()
        let start = clock.now
        while try decoder.nextFrame() != nil {
            frameCount += 1
        }
        print("  Decoded:     \(frameCount) \(frameCount == 1 ? "frame" : "frames") in \(clock.now - start)")
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
