import Foundation
import Testing

@testable import MacOcrCore

private func runStub(session: VisionSession) async throws -> OCRResult {
	OCRResult(text: "stub-result", observations: [])
}

@Suite("BatchRunner")
struct BatchRunnerTests {
	@Test func emptySourcesReturnsImmediately() async throws {
		let writer = try OCROutputWriter(format: .text, outputMode: .off, totalSources: 0)
		var progressCalled = false
		try await BatchRunner.run(
			sources: [],
			output: writer,
			onProgress: { _, _, _, _ in progressCalled = true },
			runPage: runStub
		)
		#expect(!progressCalled)
	}

	@Test func singleSourceWritesOutputAndReportsProgress() async throws {
		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("batch-runner-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }

		let fixture = EngineTestSupport.fixturesURL.appendingPathComponent("hello.png")
		let outputPath = tempDir.appendingPathComponent("out.txt").path
		let writer = try OCROutputWriter(format: .text, outputMode: .static(outputPath), totalSources: 1)

		var pages: [Int] = []
		try await BatchRunner.run(
			sources: [.file(fixture.path)],
			output: writer,
			onProgress: { _, _, page, _ in pages.append(page) },
			runPage: runStub
		)

		#expect(pages == [1])
		let written = try String(contentsOfFile: outputPath, encoding: .utf8)
		#expect(written.contains("stub-result"))
	}

	@Test func continuesAfterMissingSourceAndThrowsBatchRunFailure() async throws {
		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("batch-runner-failsoft-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }

		let fixture = EngineTestSupport.fixturesURL.appendingPathComponent("hello.png")
		let writer = try OCROutputWriter(format: .text, outputMode: .directory(tempDir.path), totalSources: 2)

		await #expect(throws: BatchRunFailure.self) {
			try await BatchRunner.run(
				sources: [.file("/nonexistent-\(UUID().uuidString).png"), .file(fixture.path)],
				output: writer,
				runPage: runStub
			)
		}

		let expected = tempDir.appendingPathComponent("hello.png.txt").path
		#expect(FileManager.default.fileExists(atPath: expected))
	}
}
