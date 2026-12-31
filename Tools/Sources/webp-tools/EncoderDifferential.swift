import Foundation
import RasterWebP

#if canImport(ImageIO)
    import ImageIO
#endif

/// Encodes random images with random options and checks that libwebp decodes each file to the
/// encoded pixels and reads its metadata, and on Apple platforms that ImageIO decodes it too.
///
/// With `keep`, the files stay in that directory with `expected.tsv`, the FNV-1a hash of the
/// RGBA pixels of each, for decoders that run elsewhere.
func runEncoderDifferentialTest(iterations: Int, seed: UInt64, keep: URL?) throws {
    var generator = SplitMix64(state: seed)
    var failures: [String] = []
    var expectedHashes = ""
    if let keep {
        try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
    }

    try withTemporaryDirectory { work in
        for iteration in 0..<iterations {
            let image = randomImage(&generator)
            let (effort, level) = efforts[generator.next(upTo: efforts.count)]
            let format = [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8][generator.next(upTo: 4)]
            var options = WebPLosslessEncodingOptions(effort: level)
            options.preservesTransparentColor = generator.next(upTo: 4) != 0
            var metadata = WebPMetadata()
            if generator.next(upTo: 4) == 0 {
                func payload() -> [UInt8]? {
                    generator.next(upTo: 2) == 0
                        ? nil : (0..<1 + generator.next(upTo: 300)).map { _ in generator.byte() }
                }
                metadata = WebPMetadata(iccProfile: payload(), exif: payload(), xmp: payload())
            }

            let (pixels, expected) = layout(
                image,
                format: format,
                preservesTransparentColor: options.preservesTransparentColor
            )
            let bytes = try WebPEncoder.encodeLossless(
                pixels,
                width: image.width,
                height: image.height,
                pixelFormat: format,
                metadata: metadata,
                options: options
            )
            let name = String(format: "%05d.webp", iteration)
            let file = (keep ?? work).appendingPathComponent(name)
            try Data(bytes).write(to: file)
            expectedHashes += "\(name)\t\(String(format: "%016llx", expected.withUnsafeBytes(fnv1a)))\n"

            let metadataSizes = [metadata.iccProfile, metadata.exif, metadata.xmp]
                .map { $0.map { String($0.count) } ?? "-" }
            let description =
                "\(iteration): \(image.width)×\(image.height), \(effort), \(format.bytesPerPixel) bytes per pixel, "
                + "transparent color \(options.preservesTransparentColor ? "kept" : "cleared"), "
                + "metadata \(metadataSizes.joined(separator: "/"))"
            let problems = try check(file, expected: expected, metadata: metadata, in: work)
            if !problems.isEmpty {
                let failure = "\(description): \(problems.joined(separator: ", "))"
                failures.append(failure)
                print("mismatch at iteration \(failure)")
            }
        }
    }
    if let keep {
        try Data(expectedHashes.utf8).write(to: keep.appendingPathComponent("expected.tsv"))
    }

    #if canImport(ImageIO)
        let decoders = "dwebp, webpmux and ImageIO"
    #else
        let decoders = "dwebp and webpmux"
    #endif
    print("Checked \(iterations) encoded images with \(decoders), found \(failures.count) mismatches")
    if !failures.isEmpty {
        throw ToolFailure(description: "A decoder disagrees with the encoder")
    }
}

/// Encodes random images with loss and compares what `dwebp` decodes with this package's decoder,
/// whose alpha channel must be the original one.
func runLossyEncoderDifferentialTest(iterations: Int, seed: UInt64) throws {
    var generator = SplitMix64(state: seed)
    var failures = 0
    try withTemporaryDirectory { work in
        let file = work.appendingPathComponent("lossy.webp")
        for iteration in 0..<iterations {
            let image = randomImage(&generator)
            let (effort, level) = efforts[generator.next(upTo: efforts.count)]
            let quality = generator.next(upTo: 101)
            let format = [WebPPixelFormat.rgba8, .bgra8, .rgb8, .bgr8][generator.next(upTo: 4)]
            let (pixels, original) = layout(image, format: format, preservesTransparentColor: true)
            let bytes = try WebPEncoder.encodeLossy(
                pixels,
                width: image.width,
                height: image.height,
                pixelFormat: format,
                options: WebPLossyEncodingOptions(quality: quality, effort: level)
            )
            try Data(bytes).write(to: file)

            let decoded = try WebPDecoder.decode(bytes).pixels
            var problems = try check(file, expected: decoded, metadata: WebPMetadata(), in: work, usesImageIO: false)
            if !stride(from: 3, to: original.count, by: 4).allSatisfy({ decoded[$0] == original[$0] }) {
                problems.append("the alpha channel changed")
            }
            if !problems.isEmpty {
                failures += 1
                print(
                    "mismatch at iteration \(iteration): \(image.width)×\(image.height), \(effort), quality \(quality), "
                        + "\(format.bytesPerPixel) bytes per pixel: \(problems.joined(separator: ", "))"
                )
            }
        }
    }
    print("Checked \(iterations) lossy images with dwebp and webpmux, found \(failures) mismatches")
    if failures > 0 {
        throw ToolFailure(description: "A decoder disagrees with the lossy encoder")
    }
}

/// Returns the pixels of `image` in `format`, and the RGBA pixels that the file must decode to.
private func layout(
    _ image: TestImage,
    format: WebPPixelFormat,
    preservesTransparentColor: Bool
) -> (pixels: [UInt8], expected: [UInt8]) {
    var pixels: [UInt8] = []
    var expected: [UInt8] = []
    let swaps = format == .bgra8 || format == .bgr8
    for index in stride(from: 0, to: image.pixels.count, by: 4) {
        let red = image.pixels[index]
        let green = image.pixels[index + 1]
        let blue = image.pixels[index + 2]
        let alpha = format.bytesPerPixel == 4 ? image.pixels[index + 3] : 255
        pixels += swaps ? [blue, green, red] : [red, green, blue]
        if format.bytesPerPixel == 4 {
            pixels.append(alpha)
        }
        expected += alpha == 0 && !preservesTransparentColor ? [0, 0, 0, 0] : [red, green, blue, alpha]
    }
    return (pixels, expected)
}

/// Returns what each decoder gets wrong about a file.
private func check(
    _ file: URL,
    expected: [UInt8],
    metadata: WebPMetadata,
    in work: URL,
    usesImageIO: Bool = true
) throws -> [String] {
    var problems: [String] = []

    let decoded = work.appendingPathComponent("decoded.pam")
    if try runTool("dwebp", ["-quiet", "-pam", file.path, "-o", decoded.path]).succeeded {
        let pam = try Data(contentsOf: decoded)
        if let end = pam.range(of: Data("ENDHDR\n".utf8)), pam[end.upperBound...] == Data(expected) {
        } else {
            problems.append("dwebp decodes other pixels")
        }
    } else {
        problems.append("dwebp rejects the file")
    }

    // One run lists the chunks; the payloads that should be there are read back.
    let info = try runTool("webpmux", ["-info", file.path])
    guard info.succeeded else {
        return problems + ["webpmux rejects the file"]
    }
    let kinds = [
        ("icc", "ICC profile", metadata.iccProfile), ("exif", "EXIF metadata", metadata.exif),
        ("xmp", "XMP metadata", metadata.xmp),
    ]
    for (kind, feature, payload) in kinds {
        guard let payload else {
            if info.output.contains(feature) {
                problems.append("webpmux finds a \(kind) payload")
            }
            continue
        }
        let output = work.appendingPathComponent("payload.\(kind)")
        let result = try runTool("webpmux", ["-get", kind, file.path, "-o", output.path])
        if !result.succeeded || (try? Data(contentsOf: output)) != Data(payload) {
            problems.append("webpmux reads another \(kind) payload")
        }
    }

    #if canImport(ImageIO)
        if usesImageIO, let problem = checkImageIO(file, expected: expected) {
            problems.append(problem)
        }
    #endif
    return problems
}

#if canImport(ImageIO)
    /// Decodes a file with ImageIO, which returns straight RGBA for WebP, or RGB with an unused
    /// fourth byte for opaque images.
    private func checkImageIO(_ file: URL, expected: [UInt8]) -> String? {
        guard let data = try? Data(contentsOf: file),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let pixels = image.dataProvider?.data as Data?
        else {
            return "ImageIO rejects the file"
        }
        let opaque = image.alphaInfo == .noneSkipLast
        guard image.bitsPerPixel == 32, image.alphaInfo == .last || opaque, image.byteOrderInfo == .orderDefault
        else {
            return "ImageIO returns another layout (\(image.bitsPerPixel) bits, alpha \(image.alphaInfo.rawValue))"
        }
        var actual: [UInt8] = []
        actual.reserveCapacity(expected.count)
        for row in 0..<image.height {
            let start = row * image.bytesPerRow
            actual += pixels[start..<start + image.width * 4]
        }
        if opaque {
            for index in stride(from: 3, to: actual.count, by: 4) {
                actual[index] = 255
            }
        }
        return actual == expected ? nil : "ImageIO decodes other pixels"
    }
#endif
