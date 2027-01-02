import Foundation

/// Compiles `Tools/Oracle/anim-oracle.c` against the installed libwebp and returns the program.
func buildAnimationOracle(in work: URL) throws -> URL {
    try buildOracle("anim-oracle", library: "libwebpdemux", in: work)
}

/// Compiles `Tools/Oracle/lossless-oracle.c` against the installed libwebp and returns the program.
func buildLosslessOracle(in work: URL) throws -> URL {
    try buildOracle("lossless-oracle", library: "libwebp", in: work)
}

/// Compiles `Tools/Oracle/incremental-oracle.c` against the installed libwebp and returns the program.
func buildIncrementalOracle(in work: URL) throws -> URL {
    try buildOracle("incremental-oracle", library: "libwebp", in: work)
}

/// Compiles one of the C programs in `Tools/Oracle` with the flags that `pkg-config` gives for
/// a libwebp library.
private func buildOracle(_ name: String, library: String, in work: URL) throws -> URL {
    let flags = try runTool("pkg-config", ["--cflags", "--libs", library])
    guard flags.succeeded else {
        throw ToolFailure(description: "pkg-config cannot find \(library): \(flags.output)")
    }
    let source = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Oracle/\(name).c")
    let program = work.appendingPathComponent(name)
    let arguments = flags.output.split(whereSeparator: \.isWhitespace).map(String.init)
    try requireTool("clang", ["-O2", "-o", program.path, source.path] + arguments)
    return program
}
