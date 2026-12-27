// The test reads the repository, which is only there where the tests run on the machine that
// built them.
#if os(macOS) || os(Linux)
    import Foundation
    import Testing

    /// A Swift code block in the documentation.
    private struct Snippet: CustomTestStringConvertible {
        let location: String
        let code: String

        var testDescription: String { location }
    }

    private let repository = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Removes what may differ between a snippet and its copy in the tests: indentation, spacing,
    /// blank lines, imports and `private`.
    private func normalize(_ lines: some Sequence<Substring>) -> String {
        lines
            .map { $0.split(separator: " ").joined(separator: " ") }
            .map { $0.hasPrefix("private ") ? String($0.dropFirst("private ".count)) : $0 }
            .filter { !$0.isEmpty && !$0.hasPrefix("import ") }
            .map { $0 + "\n" }
            .joined()
    }

    private func files(in directory: String, withExtension fileExtension: String) throws -> [URL] {
        let root = repository.appending(path: directory)
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == fileExtension }
    }

    private func snippets(in file: URL) throws -> [Snippet] {
        let isSource = file.pathExtension == "swift"
        var snippets: [Snippet] = []
        var block: [Substring]?
        let text = try String(contentsOf: file, encoding: .utf8)

        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = line.drop { $0 == " " }
            if isSource {
                guard line.hasPrefix("///") else { continue }
                line = line.dropFirst(3).drop { $0 == " " }
            }
            if let lines = block, line.hasPrefix("```") {
                snippets.append(
                    Snippet(location: "\(file.lastPathComponent):\(index - lines.count)", code: normalize(lines))
                )
                block = nil
            } else if block != nil {
                block?.append(line)
            } else if line == "```swift" {
                block = []
            }
        }
        // The lines for a package manifest are not code that a test can run.
        return snippets.filter { !$0.code.hasPrefix(".package(") && !$0.code.hasPrefix(".product(") }
    }

    private func documentationSnippets() throws -> [Snippet] {
        let pages = ["README.md", "SECURITY.md"].map { repository.appending(path: $0) }
        let articles = try files(in: "Sources", withExtension: "md")
        let sources = try files(in: "Sources", withExtension: "swift")
        return try (pages + articles + sources).flatMap(snippets)
    }

    @Suite("Documentation")
    struct SnippetTests {
        @Test("Every snippet is compiled by the tests")
        func everySnippetIsCompiled() throws {
            let tests = try files(in: "Tests/DocumentationTests", withExtension: "swift")
                .map { try normalize(String(contentsOf: $0, encoding: .utf8).split(separator: "\n")) }
            let snippets = try documentationSnippets()

            #expect(snippets.count > 20)
            for snippet in snippets {
                #expect(
                    tests.contains { $0.contains(snippet.code) },
                    "\(snippet.location) has no copy in Tests/DocumentationTests:\n\(snippet.code)"
                )
            }
        }
    }
#endif
