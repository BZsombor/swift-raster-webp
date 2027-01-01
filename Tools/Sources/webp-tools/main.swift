import Foundation

// Maintainer tools that use the libwebp command-line programs as a reference.

let usage = """
    usage: webp-tools fixtures <output-directory>
           webp-tools decoder-fixtures <output-directory>
           webp-tools animation-fixtures <output-directory>
           webp-tools golden <corpus-directory> <output-file>
           webp-tools animation-golden <fixture-directory> <output-file>
           webp-tools speed <file>...
           webp-tools animation-speed <file>...
           webp-tools differential <iterations> [seed]
           webp-tools animation-differential <iterations> [seed]
           webp-tools encoder-compare <corpus-directory> <cache-file>
           webp-tools encode-one <fast|balanced|best> <runs> <source.pam> <output.webp> [--inexact]
           webp-tools encode-animation <fast|balanced|best> <runs> <output.webp> <frame.pam>...
           webp-tools animation-compare <corpus-directory>
           webp-tools lossy-animation-compare <corpus-directory>
           webp-tools encode-lossy <fast|balanced|best> <quality> <runs> <source.pam> <output.webp>
           webp-tools lossy-compare <corpus-directory> [category]...
           webp-tools metadata-check
           webp-tools encoder-differential <iterations> [seed] [keep-directory]
           webp-tools lossy-encoder-differential <iterations> [seed]
           webp-tools animation-encoder-differential <iterations> [seed]
    """

let arguments = Array(CommandLine.arguments.dropFirst())

do {
    switch (arguments.first, arguments.count) {
    case ("fixtures", 2):
        try generateFixtures(in: URL(fileURLWithPath: arguments[1]))
    case ("decoder-fixtures", 2):
        try generateDecoderFixtures(in: URL(fileURLWithPath: arguments[1]))
    case ("animation-fixtures", 2):
        try generateAnimationFixtures(in: URL(fileURLWithPath: arguments[1]))
    case ("animation-golden", 3):
        try generateAnimationGolden(
            fixtures: URL(fileURLWithPath: arguments[1]),
            output: URL(fileURLWithPath: arguments[2])
        )
    case ("golden", 3):
        try generateGolden(
            corpus: URL(fileURLWithPath: arguments[1]),
            output: URL(fileURLWithPath: arguments[2])
        )
    case ("animation-speed", 2...):
        try measureAnimationSpeed(files: arguments.dropFirst().map { URL(fileURLWithPath: $0) })
    case ("speed", 2...):
        try measureSpeed(files: arguments.dropFirst().map { URL(fileURLWithPath: $0) })
    case ("differential", 2...3):
        guard let iterations = Int(arguments[1]) else {
            throw ToolFailure(description: usage)
        }
        let seed = arguments.count == 3 ? UInt64(arguments[2]) : nil
        try runDifferentialTest(iterations: iterations, seed: seed ?? 1)
    case ("animation-differential", 2...3):
        guard let iterations = Int(arguments[1]) else {
            throw ToolFailure(description: usage)
        }
        let seed = arguments.count == 3 ? UInt64(arguments[2]) : nil
        try runAnimationDifferentialTest(iterations: iterations, seed: seed ?? 1)
    case ("animation-encoder-differential", 2...3):
        guard let iterations = Int(arguments[1]) else {
            throw ToolFailure(description: usage)
        }
        let seed = arguments.count == 3 ? UInt64(arguments[2]) : nil
        try runAnimationEncoderDifferentialTest(iterations: iterations, seed: seed ?? 1)
    case ("animation-compare", 2):
        try compareAnimations(corpus: URL(fileURLWithPath: arguments[1]))
    case ("lossy-animation-compare", 2):
        try compareLossyAnimations(corpus: URL(fileURLWithPath: arguments[1]))
    case ("encode-lossy-animation", 6...):
        guard let quality = Int(arguments[2]), let runs = Int(arguments[3]) else {
            throw ToolFailure(description: usage)
        }
        try encodeLossyAnimation(
            effort: arguments[1],
            quality: quality,
            runs: runs,
            sources: arguments[5...].map { URL(fileURLWithPath: $0) },
            output: URL(fileURLWithPath: arguments[4])
        )
    case ("encode-animation", 5...):
        guard let runs = Int(arguments[2]) else {
            throw ToolFailure(description: usage)
        }
        try encodeAnimation(
            effort: arguments[1],
            runs: runs,
            sources: arguments[4...].map { URL(fileURLWithPath: $0) },
            output: URL(fileURLWithPath: arguments[3])
        )
    case ("encode-one", 5...6):
        guard let runs = Int(arguments[2]), arguments.count == 5 || arguments[5] == "--inexact" else {
            throw ToolFailure(description: usage)
        }
        try encodeOne(
            effort: arguments[1],
            runs: runs,
            source: URL(fileURLWithPath: arguments[3]),
            output: URL(fileURLWithPath: arguments[4]),
            preservesTransparentColor: arguments.count == 5
        )
    case ("encode-lossy", 6):
        guard let quality = Int(arguments[2]), let runs = Int(arguments[3]) else {
            throw ToolFailure(description: usage)
        }
        try encodeLossy(
            effort: arguments[1],
            quality: quality,
            runs: runs,
            source: URL(fileURLWithPath: arguments[4]),
            output: URL(fileURLWithPath: arguments[5])
        )
    case ("lossy-compare", 2...):
        let categories =
            arguments.count > 2 ? Array(arguments[2...]) : ["photo_kodak", "photo_wikipedia", "screenshot_web"]
        try compareLossyEncoders(corpus: URL(fileURLWithPath: arguments[1]), categories: categories)
    case ("encoder-differential", 2...4):
        guard let iterations = Int(arguments[1]) else {
            throw ToolFailure(description: usage)
        }
        let seed = arguments.count >= 3 ? UInt64(arguments[2]) : nil
        try runEncoderDifferentialTest(
            iterations: iterations,
            seed: seed ?? 1,
            keep: arguments.count == 4 ? URL(fileURLWithPath: arguments[3]) : nil
        )
    case ("lossy-encoder-differential", 2...3):
        guard let iterations = Int(arguments[1]) else {
            throw ToolFailure(description: usage)
        }
        let seed = arguments.count == 3 ? UInt64(arguments[2]) : nil
        try runLossyEncoderDifferentialTest(iterations: iterations, seed: seed ?? 1)
    case ("metadata-check", 1):
        try checkMetadata()
    case ("encoder-compare", 3):
        try compareEncoders(
            corpus: URL(fileURLWithPath: arguments[1]),
            cache: URL(fileURLWithPath: arguments[2])
        )
    default:
        print(usage)
        exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
