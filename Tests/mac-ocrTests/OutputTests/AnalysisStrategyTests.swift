import Foundation
import Testing

@testable import MacOcrCore

private func makeLoader(sourcePath: String) -> ImageLoader {
	ImageLoader(count: 1, sourcePath: sourcePath, load: { _ in throw MessageError("unused") })
}

@Suite("OCROutputWriter")
struct AnalysisStrategyTests {
	@Test func textFormatPrintsTextOutput() throws {
		let writer = try OCROutputWriter(format: .text, outputMode: .off, totalSources: 1)
		try writer.emit(
			OCRResult(text: "hello", observations: []),
			source: .file("/fixture.png"),
			page: 1,
			pageCount: 1,
			width: 100,
			height: 100
		)
		try writer.finish()
	}

	@Test func jsonlFormatDoesNotThrow() throws {
		let writer = try OCROutputWriter(format: .jsonl, outputMode: .off, totalSources: 1)
		try writer.emit(
			OCRResult(text: "jsonl-result", observations: []),
			source: .file("/fixture.png"),
			page: 1,
			pageCount: 1,
			width: 100,
			height: 100
		)
		try writer.finish()
	}

	@Test func jsonFormatAccumulatesAndFlushesOnFinish() throws {
		let writer = try OCROutputWriter(format: .json, outputMode: .off, totalSources: 1)
		try writer.emit(
			OCRResult(text: "first", observations: []),
			source: .file("/fixture.png"),
			page: 1,
			pageCount: 1,
			width: 100,
			height: 100
		)
		try writer.emit(
			OCRResult(text: "second", observations: []),
			source: .file("/fixture.png"),
			page: 1,
			pageCount: 1,
			width: 100,
			height: 100
		)
		try writer.finish()
	}

	@Test func outputTemplateCapturesAndFlushesOnSourceDone() async throws {
		let tempDir = FileManager.default.temporaryDirectory
		let tempFile = tempDir.appendingPathComponent("writer-test-\(UUID().uuidString).png")
		let fixture = EngineTestSupport.fixturesURL.appendingPathComponent("hello.png")
		try FileManager.default.copyItem(at: fixture, to: tempFile)
		defer { try? FileManager.default.removeItem(at: tempFile) }

		let writer = try OCROutputWriter(
			format: .text,
			outputMode: .template(try OutputTemplate(template: "[dir]/[name].txt")),
			totalSources: 1
		)
		let loader = try await openSource(.file(tempFile.path))
		try writer.emit(
			OCRResult(text: "written", observations: []),
			source: .file(tempFile.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)
		try writer.finishSource(loader: loader)

		let outputPath = tempFile.deletingPathExtension().path + ".txt"
		defer { try? FileManager.default.removeItem(atPath: outputPath) }
		let written = try String(contentsOfFile: outputPath, encoding: .utf8)
		#expect(written.contains("written"))
	}

	@Test func outputDirectoryModeWritesAndCreatesMissingDirs() async throws {
		let root = FileManager.default.temporaryDirectory
			.appendingPathComponent("writer-dir-\(UUID().uuidString)")
		let tempFile = root.appendingPathComponent("hello.png")
		let outputDir = root.appendingPathComponent("nested/new/dir")
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }

		let fixture = EngineTestSupport.fixturesURL.appendingPathComponent("hello.png")
		try FileManager.default.copyItem(at: fixture, to: tempFile)

		let writer = try OCROutputWriter(
			format: .text,
			outputMode: .directory(outputDir.path),
			totalSources: 1
		)
		let loader = try await openSource(.file(tempFile.path))
		try writer.emit(
			OCRResult(text: "dir-written", observations: []),
			source: .file(tempFile.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)
		try writer.finishSource(loader: loader)

		let expectedPath = outputDir.appendingPathComponent("hello.png.txt").path
		#expect(FileManager.default.fileExists(atPath: expectedPath))
		let written = try String(contentsOfFile: expectedPath, encoding: .utf8)
		#expect(written.contains("dir-written"))
	}

	@Test func outputTemplateModeRendersPlaceholders() async throws {
		let root = FileManager.default.temporaryDirectory
			.appendingPathComponent("writer-tmpl-\(UUID().uuidString)")
		let inputFile = root.appendingPathComponent("hello.png")
		let outputDir = root.appendingPathComponent("out")
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }

		let fixture = EngineTestSupport.fixturesURL.appendingPathComponent("hello.png")
		try FileManager.default.copyItem(at: fixture, to: inputFile)

		let template = try OutputTemplate(template: outputDir.path + "/[name]-processed.[ext].txt")
		let writer = try OCROutputWriter(format: .text, outputMode: .template(template), totalSources: 1)
		let loader = try await openSource(.file(inputFile.path))
		try writer.emit(
			OCRResult(text: "template-result", observations: []),
			source: .file(inputFile.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)
		try writer.finishSource(loader: loader)

		let expectedPath = outputDir.appendingPathComponent("hello-processed.png.txt").path
		#expect(FileManager.default.fileExists(atPath: expectedPath))
		let written = try String(contentsOfFile: expectedPath, encoding: .utf8)
		#expect(written.contains("template-result"))
	}

	@Test func outputTemplateCollisionDoesNotOverwriteFirstOutput() throws {
		let root = FileManager.default.temporaryDirectory
			.appendingPathComponent("writer-collision-\(UUID().uuidString)")
		let firstInput = root.appendingPathComponent("a/report.png")
		let secondInput = root.appendingPathComponent("b/report.png")
		let outputPath = root.appendingPathComponent("out/report.txt")
		try FileManager.default.createDirectory(at: firstInput.deletingLastPathComponent(), withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: secondInput.deletingLastPathComponent(), withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }

		let template = try OutputTemplate(template: root.appendingPathComponent("out/[name].txt").path)
		let writer = try OCROutputWriter(format: .text, outputMode: .template(template), totalSources: 2)

		try writer.emit(
			OCRResult(text: "first-output", observations: []),
			source: .file(firstInput.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)
		try writer.finishSource(loader: makeLoader(sourcePath: firstInput.path))

		try writer.emit(
			OCRResult(text: "second-output", observations: []),
			source: .file(secondInput.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)
		#expect(throws: (any Error).self) {
			try writer.finishSource(loader: makeLoader(sourcePath: secondInput.path))
		}

		let written = try String(contentsOfFile: outputPath.path, encoding: .utf8)
		#expect(written.contains("first-output"))
		#expect(!written.contains("second-output"))
	}

	@Test func outputTemplateDoesNotReplaceInput() throws {
		let root = FileManager.default.temporaryDirectory
			.appendingPathComponent("writer-input-collision-\(UUID().uuidString)")
		let firstInput = root.appendingPathComponent("scan.png")
		let laterInput = root.appendingPathComponent("scan.txt")
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try FileManager.default.copyItem(at: EngineTestSupport.fixturesURL.appendingPathComponent("hello.png"), to: firstInput)
		let originalLaterInput = Data("analysis input must remain intact".utf8)
		try originalLaterInput.write(to: laterInput)

		let writer = try OCROutputWriter(
			format: .text,
			outputMode: .template(try OutputTemplate(template: root.appendingPathComponent("[name].txt").path)),
			totalSources: 2,
			inputPathKeys: inputPathCollisionKeys(for: [.file(firstInput.path), .file(laterInput.path)])
		)
		try writer.emit(
			OCRResult(text: "first-output", observations: []),
			source: .file(firstInput.path),
			page: 1,
			pageCount: 1,
			width: 10,
			height: 10
		)

		#expect(throws: MessageError.self) {
			try writer.finishSource(loader: makeLoader(sourcePath: firstInput.path))
		}
		#expect(try Data(contentsOf: laterInput) == originalLaterInput)
	}
}
