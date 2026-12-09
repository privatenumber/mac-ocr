import Foundation
import Testing

@testable import MacOcrCore

@Suite(.serialized) struct DocumentMarkdownTests {
	@Test func escapesBackslashesBeforePipesInTableCells() {
		#expect(escapeTableCell("red\\|blue") == "red\\\\\\|blue")
		#expect(escapeTableCell("a | b\nc") == "a \\| b c")
	}
	@Test func rendersTableAsGitHubFlavoredMarkdown() throws {
		guard #available(macOS 26.0, *) else { return }
		let fixture = URL(fileURLWithPath: TestSupport.fixturePath("hello.png"))
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.appendingPathComponent("quality/fixtures/table.png")
			.path
		let result = try TestSupport.run([fixture, "--format", "markdown"])
		#expect(result.exitCode == 0, "stderr: \(result.stderr)")
		#expect(result.stdout.contains("| Product | Units | Price | Amount |"), "stdout:\n\(result.stdout)")
		#expect(result.stdout.contains("| --- | --- | --- | --- |"), "stdout:\n\(result.stdout)")
		#expect(result.stdout.contains("| Pencils | 12 | 2.50 | 30.00 |"), "stdout:\n\(result.stdout)")
		#expect(result.stdout.contains("| Folders | 8 | 4.25 | 34.00 |"), "stdout:\n\(result.stdout)")
		// Table cells must not be duplicated outside the Markdown table.
		let pencilLines = result.stdout.split(separator: "\n").filter { $0.contains("Pencils") }
		#expect(pencilLines.count == 1, "expected table row once, got: \(pencilLines)")
	}

	@Test func preservesMultiColumnReadingOrderInMarkdown() throws {
		guard #available(macOS 26.0, *) else { return }
		let fixture = URL(fileURLWithPath: TestSupport.fixturePath("hello.png"))
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.appendingPathComponent("quality/fixtures/two-column-pages.pdf")
			.path
		let result = try TestSupport.run([fixture, "--format", "markdown"])
		#expect(result.exitCode == 0, "stderr: \(result.stderr)")
		#expect(result.stdout.contains("# Notes from the Garden and Library"))
		let gardenPara2 = try #require(result.stdout.range(of: "Each bed has a wooden label"))
		let libraryPara1 = try #require(result.stdout.range(of: "The library opens its reading room"))
		#expect(gardenPara2.lowerBound < libraryPara1.lowerBound, "left column must finish before right column starts")
	}

	@Test func supportsMdAliasAndMarkdownFileExtension() throws {
		guard #available(macOS 26.0, *) else { return }
		let tempDir = NSTemporaryDirectory() + "mac-ocr-md-\(UUID().uuidString)"
		try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(atPath: tempDir) }

		let fixture = TestSupport.fixturePath("hello.png")
		let result = try TestSupport.run([fixture, "-f", "md", "-o", tempDir + "/"])
		#expect(result.exitCode == 0, "stderr: \(result.stderr)")

		let expectedFile = tempDir + "/hello.png.md"
		#expect(FileManager.default.fileExists(atPath: expectedFile))
		let content = try String(contentsOfFile: expectedFile, encoding: .utf8)
		#expect(content.contains("Hello World"))
	}

	@Test func rejectsIncompatibleFlagsWithMarkdownFormat() throws {
		guard #available(macOS 26.0, *) else { return }
		let fixture = TestSupport.fixturePath("hello.png")
		for (args, expectedMessage) in [
			([fixture, "--format", "markdown", "--fast"], "--fast cannot be combined with --format markdown"),
			([fixture, "--format", "markdown", "--max-candidates", "2"], "--max-candidates cannot be combined with --format markdown"),
			([fixture, "--format", "markdown", "--confidence", "0.5"], "--confidence cannot be combined with --format markdown"),
		] {
			let result = try TestSupport.run(args)
			#expect(result.exitCode == 64, "args: \(args), stderr: \(result.stderr)")
			#expect(result.stderr.contains(expectedMessage), "args: \(args), stderr: \(result.stderr)")
		}
	}
}
