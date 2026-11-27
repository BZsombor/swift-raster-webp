import Foundation
import RasterWebP

/// Encodes images with every combination of metadata and checks the files with libwebp:
/// `webpmux` must read back each payload and find no other, and `dwebp` must decode the
/// encoded pixels.
func checkMetadata() throws {
    var generator = SplitMix64(state: 1)
    // Payloads of odd and even sizes, and none.
    let payloads: [[UInt8]?] = [nil, [1, 2, 3], (0..<1000).map { _ in generator.byte() }]
    let images = [
        TestImage.gradient(width: 17, height: 9, translucent: false),
        TestImage.gradient(width: 16, height: 9, translucent: true),
    ]

    try withTemporaryDirectory { work in
        var count = 0
        for iccProfile in payloads {
            for exif in payloads {
                for xmp in payloads {
                    let metadata = WebPMetadata(iccProfile: iccProfile, exif: exif, xmp: xmp)
                    for image in images {
                        try check(image, metadata, in: work)
                        count += 1
                    }
                }
            }
        }
        print("webpmux and dwebp read \(count) files as encoded")
    }
}

private func check(_ image: TestImage, _ metadata: WebPMetadata, in work: URL) throws {
    let file = work.appendingPathComponent("image.webp")
    let encoded = try WebPEncoder.encodeLossless(
        image.pixels,
        width: image.width,
        height: image.height,
        options: WebPEncodingOptions(metadata: metadata)
    )
    try Data(encoded).write(to: file)
    let description = "\(image.width)×\(image.height) with \(metadata)"

    guard try runTool("webpmux", ["-info", file.path]).succeeded else {
        throw ToolFailure(description: "webpmux rejects the file of \(description)")
    }
    for (kind, payload) in [("icc", metadata.iccProfile), ("exif", metadata.exif), ("xmp", metadata.xmp)] {
        let output = work.appendingPathComponent("payload.\(kind)")
        try? FileManager.default.removeItem(at: output)
        let result = try runTool("webpmux", ["-get", kind, file.path, "-o", output.path])
        if let payload {
            guard result.succeeded, try Data(contentsOf: output) == Data(payload) else {
                throw ToolFailure(description: "webpmux reads another \(kind) payload from \(description)")
            }
        } else if result.succeeded {
            throw ToolFailure(description: "webpmux finds a \(kind) payload in \(description)")
        }
    }

    let decoded = work.appendingPathComponent("decoded.pam")
    try requireTool("dwebp", [file.path, "-pam", "-o", decoded.path])
    let pam = try Data(contentsOf: decoded)
    guard let end = pam.range(of: Data("ENDHDR\n".utf8)), pam[end.upperBound...] == Data(image.pixels) else {
        throw ToolFailure(description: "dwebp decodes other pixels from \(description)")
    }
}
