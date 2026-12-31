import Foundation

/// Compiles `Tools/Oracle/anim-oracle.c` against the installed libwebp and returns the program.
func buildAnimationOracle(in work: URL) throws -> URL {
    try buildOracle("anim-oracle", libraries: ["libwebpdemux"], in: work)
}

/// Compiles `Tools/Oracle/encoder-oracle.c` against the installed libwebp and returns the program.
func buildEncoderOracle(in work: URL) throws -> URL {
    try buildOracle("encoder-oracle", libraries: ["libwebpmux", "libwebp"], in: work)
}

/// Compiles one of the C programs in `Tools/Oracle` with the flags that `pkg-config` gives for
/// the libwebp libraries.
private func buildOracle(_ name: String, libraries: [String], in work: URL) throws -> URL {
    let flags = try runTool("pkg-config", ["--cflags", "--libs"] + libraries)
    guard flags.succeeded else {
        let names = libraries.joined(separator: " and ")
        throw ToolFailure(description: "pkg-config cannot find \(names): \(flags.output)")
    }
    let source = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Oracle/\(name).c")
    let program = work.appendingPathComponent(name)
    let arguments = flags.output.split(whereSeparator: \.isWhitespace).map(String.init)
    try requireTool("clang", ["-O2", "-o", program.path, source.path] + arguments + ["-lm"])
    return program
}
