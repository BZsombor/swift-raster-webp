import RasterWebP
import Testing

/// The encoder produces the same file on every platform, 32-bit WebAssembly included. These
/// hashes change whenever the encoder's choices change; a failure prints the new value.
@Suite("Determinism")
struct DeterminismTests {
    static func fnv1a(_ bytes: [UInt8]) -> UInt64 {
        bytes.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }

    static let efforts: [(name: String, effort: WebPEncodingEffort)] = [
        ("fast", .fast), ("balanced", .balanced), ("best", .best),
    ]

    typealias Case = (
        name: String, width: Int, height: Int, pixels: [UInt8], metadata: WebPMetadata,
        options: WebPLosslessEncodingOptions
    )

    /// The images, each with the metadata and options that it is encoded with.
    static let cases: [Case] =
        RoundTripTests.images.flatMap { image in
            efforts.map { effort in
                (
                    "\(image.name), \(effort.name)", image.width, image.height, image.pixels, WebPMetadata(),
                    WebPLosslessEncodingOptions(effort: effort.effort)
                )
            }
        }
        + efforts.map { effort in
            (
                "icon without transparent color, \(effort.name)", 48, 40,
                TestImage.icon(width: 48, height: 40, seed: 12), WebPMetadata(),
                WebPLosslessEncodingOptions(effort: effort.effort, preservesTransparentColor: false)
            )
        } + [
            (
                "gradient with metadata, balanced", 67, 45, TestImage.gradient(width: 67, height: 45),
                WebPMetadata(iccProfile: [1, 2, 3], exif: [4, 5], xmp: [6]), WebPLosslessEncodingOptions()
            )
        ]

    static let hashes: [String: UInt64] = [
        "16 colors, balanced": 0xF8BA3A39A7AD1736,
        "16 colors, best": 0xB6E9FD36329943BE,
        "16 colors, fast": 0xF8BA3A39A7AD1736,
        "17 colors, balanced": 0xBAB6AF8734095ECE,
        "17 colors, best": 0xB1C9C43C1D156100,
        "17 colors, fast": 0xBAB6AF8734095ECE,
        "1×1, balanced": 0x4B6B580B27B8BB0B,
        "1×1, best": 0x4B6B580B27B8BB0B,
        "1×1, fast": 0x4B6B580B27B8BB0B,
        "1×9, balanced": 0x5630D25B43F105C,
        "1×9, best": 0x5630D25B43F105C,
        "1×9, fast": 0xA7DC95260CE647C8,
        "256 colors, balanced": 0x8C9B2191885BD4DF,
        "256 colors, best": 0x8C9B2191885BD4DF,
        "256 colors, fast": 0x8C9B2191885BD4DF,
        "300 colors, balanced": 0xC2249E8FD655396C,
        "300 colors, best": 0x1047BA54BA217452,
        "300 colors, fast": 0xC2249E8FD655396C,
        "9×1, balanced": 0xFE8FFA4DB65D0F1B,
        "9×1, best": 0xFE8FFA4DB65D0F1B,
        "9×1, fast": 0x9A892E5A9359BEAF,
        "five colors, balanced": 0x5C5D3D616F3F36FD,
        "five colors, best": 0x5C5D3D616F3F36FD,
        "five colors, fast": 0x5C5D3D616F3F36FD,
        "gradient with metadata, balanced": 0xBDAE0E2F31EAECEE,
        "gradient, balanced": 0x743069B9FB7DCF91,
        "gradient, best": 0xB6B2B38C154D3EAF,
        "gradient, fast": 0xDD7007D8FCA9FA62,
        "icon without transparent color, balanced": 0x68CD323D385F1F22,
        "icon without transparent color, best": 0x33D28F3B734055E9,
        "icon without transparent color, fast": 0xDBE7E49832F1DA7F,
        "long runs, balanced": 0x4D8B131ADFE538D9,
        "long runs, best": 0x4D8B131ADFE538D9,
        "long runs, fast": 0x4D8B131ADFE538D9,
        "noise, balanced": 0x75FDE71E89427D9B,
        "noise, best": 0xB3B266EDA1459E1C,
        "noise, fast": 0x897F21650FC8ADFE,
        "regions, balanced": 0xBE1EDD6ABE185265,
        "regions, best": 0x1B4D572477F69FF1,
        "regions, fast": 0xE07624F90FD2E056,
        "smooth, balanced": 0x219A3793061ADBF6,
        "smooth, best": 0x25092F41B4C342F0,
        "smooth, fast": 0x646BF70D186F94CD,
        "solid, balanced": 0xE2541D8E3AED0359,
        "solid, best": 0xE2541D8E3AED0359,
        "solid, fast": 0xE2541D8E3AED0359,
        "three colors, balanced": 0x74D1F87114B35B8E,
        "three colors, best": 0x74D1F87114B35B8E,
        "three colors, fast": 0x74D1F87114B35B8E,
        "tiles, balanced": 0x2B52A92CA0FF4D9,
        "tiles, best": 0xEFEB43F6CCC03C8C,
        "tiles, fast": 0x67F16DDED42CDE2C,
        "two colors, balanced": 0xC0EDAB963AD0907F,
        "two colors, best": 0xC0EDAB963AD0907F,
        "two colors, fast": 0xC0EDAB963AD0907F,
    ]

    @Test("Every file has its recorded hash", arguments: cases.indices)
    func golden(index: Int) throws {
        let test = Self.cases[index]
        let file = try WebPEncoder.encodeLossless(
            test.pixels,
            width: test.width,
            height: test.height,
            metadata: test.metadata,
            options: test.options
        )
        let hash = Self.fnv1a(file)
        let recorded = Self.hashes[test.name]
        #expect(
            recorded == hash,
            "\"\(test.name)\": 0x\(String(hash, radix: 16, uppercase: true)),"
        )
    }

    static let lossyCases: [(name: String, alpha: Bool, quality: Int, effort: WebPEncodingEffort)] =
        efforts.flatMap { effort in
            [("opaque, 0", false, 0), ("opaque, 75", false, 75), ("alpha, 75", true, 75), ("opaque, 100", false, 100)]
                .map { ("\($0.0), \(effort.name)", $0.1, $0.2, effort.effort) }
        }

    static let lossyHashes: [String: UInt64] = [
        "alpha, 75, balanced": 0x6AAFF73734451F37,
        "alpha, 75, best": 0x849EDE29A0BE7F99,
        "alpha, 75, fast": 0x976C9AE86F2A7485,
        "opaque, 0, balanced": 0x1CB6A0D0A98A9DCD,
        "opaque, 0, best": 0xDB9F9613F911E99A,
        "opaque, 0, fast": 0x8A778D094EA54C9C,
        "opaque, 100, balanced": 0x517D2E2EFB905D8F,
        "opaque, 100, best": 0xDC7A88E4618D6BFF,
        "opaque, 100, fast": 0x259B2DFE232B9F58,
        "opaque, 75, balanced": 0x7721EEBAD63E15AA,
        "opaque, 75, best": 0x9993D6B5ECD083BE,
        "opaque, 75, fast": 0x588C9BE3255A795A,
    ]

    @Test("Every lossy file has its recorded hash", arguments: lossyCases.indices)
    func lossyGolden(index: Int) throws {
        let test = Self.lossyCases[index]
        var pixels = LossyEncoderTests.scene(width: 150, height: 101, seed: 11)
        if test.alpha {
            let icon = TestImage.icon(width: 150, height: 101, seed: 12)
            for index in stride(from: 3, to: pixels.count, by: 4) { pixels[index] = icon[index] }
        }
        let options = WebPLossyEncodingOptions(quality: test.quality, effort: test.effort)
        let hash = Self.fnv1a(try WebPEncoder.encodeLossy(pixels, width: 150, height: 101, options: options))
        #expect(
            Self.lossyHashes[test.name] == hash,
            "\"\(test.name)\": 0x\(String(hash, radix: 16, uppercase: true)),"
        )
    }
}
