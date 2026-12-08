import Foundation
import Testing

@testable import MacOcrCore

@Suite("PageResult")
struct ResultEnvelopeTests {
	@Test func encodesCommonFieldsAndFlattensOCRResult() throws {
		let entry = PageResult(
			source: .file("/tmp/hello.png"),
			page: 2,
			pageCount: 3,
			width: 640,
			height: 480,
			result: OCRResult(text: "Page Two", observations: [])
		)

		let data = try JSONEncoder().encode(entry)
		let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
		#expect(json["page"] as? Int == 2)
		#expect(json["pageCount"] as? Int == 3)
		#expect(json["width"] as? Int == 640)
		#expect(json["height"] as? Int == 480)
		#expect(json["text"] as? String == "Page Two")
		#expect((json["observations"] as? [Any])?.isEmpty == true)
	}

	@Test func displayLabelSinglePage() {
		let entry = PageResult(
			source: .file("/tmp/hello.png"),
			page: 1,
			pageCount: 1,
			width: 400,
			height: 100,
			result: OCRResult(text: "", observations: [])
		)
		#expect(entry.displayLabel == "/tmp/hello.png")
	}

	@Test func displayLabelMultiPage() {
		let entry = PageResult(
			source: .file("/tmp/doc.pdf"),
			page: 2,
			pageCount: 3,
			width: 800,
			height: 1200,
			result: OCRResult(text: "", observations: [])
		)
		#expect(entry.displayLabel == "/tmp/doc.pdf (page 2/3)")
	}
}
