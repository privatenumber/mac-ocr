import Foundation
import Testing

@testable import MacOcrCore

private let unencodeableResult = OCRResult(
	text: "bad",
	observations: [
		Observation(
			text: "bad",
			confidence: .nan,
			requestRevision: 1,
			boundingBox: BoundingBox(x: 0, y: 0, width: 1, height: 1),
			candidates: []
		)
	]
)

@Suite("JSON encoding error propagation")
struct JSONEncodingErrorTests {
	@Test func encodeJSONLineThrowsOnEncodingFailure() {
		#expect(throws: (any Error).self) {
			_ = try encodeJSONLine(unencodeableResult)
		}
	}

	@Test func encodeJSONArrayThrowsOnEncodingFailure() {
		#expect(throws: (any Error).self) {
			_ = try encodeJSONArray([unencodeableResult])
		}
	}

	@Test func jsonlWriterPropagatesEncodingError() throws {
		let writer = try OCROutputWriter(format: .jsonl, outputMode: .off, totalSources: 1)
		#expect(throws: (any Error).self) {
			try writer.emit(unencodeableResult, source: .file("/fixture.png"), page: 1, pageCount: 1, width: 100, height: 100)
		}
	}

	@Test func jsonWriterPropagatesEncodingErrorOnFinish() throws {
		let writer = try OCROutputWriter(format: .json, outputMode: .off, totalSources: 1)
		try writer.emit(unencodeableResult, source: .file("/fixture.png"), page: 1, pageCount: 1, width: 100, height: 100)
		#expect(throws: (any Error).self) {
			try writer.finish()
		}
	}
}
