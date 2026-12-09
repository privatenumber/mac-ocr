import CoreGraphics
import Foundation
import Vision

public struct DocumentUnavailableError: LocalizedError {
	public init() {}

	public var errorDescription: String? {
		"Markdown format requires macOS 26 or later"
	}
}

/// Runs Apple Vision's macOS 26+ `RecognizeDocumentsRequest` and formats the
/// detected layout (title, paragraphs, lists, tables) as GitHub-Flavored
/// Markdown in Vision's reading order.
public enum DocumentMarkdownEngine {
	public static func checkAvailability() throws {
		guard #available(macOS 26.0, *) else {
			throw DocumentUnavailableError()
		}
	}

	public static func run(session: VisionSession, options: OCROptions) async throws -> OCRResult {
		guard #available(macOS 26.0, *) else {
			throw DocumentUnavailableError()
		}
		try Task.checkCancellation()
		let markdown = try await recognizeMarkdown(session: session, options: options)
		return OCRResult(text: markdown, observations: [])
	}
}

@available(macOS 26.0, *)
private func recognizeMarkdown(session: VisionSession, options: OCROptions) async throws -> String {
	var request = RecognizeDocumentsRequest()
	var textOptions = request.textRecognitionOptions
	textOptions.automaticallyDetectLanguage = options.languages.isEmpty
	textOptions.recognitionLanguages = options.languages.map(Locale.Language.init(identifier:))
	textOptions.useLanguageCorrection = options.usesLanguageCorrection
	textOptions.customWords = options.customWords
	if let explicitMinHeight = options.minimumTextHeight {
		textOptions.minimumTextHeightFraction = explicitMinHeight
	}
	request.textRecognitionOptions = textOptions
	request.barcodeDetectionOptions.enabled = false
	if let regionOfInterest = options.regionOfInterest {
		request.regionOfInterest = NormalizedRect(normalizedRect: CGRect(regionOfInterest))
	}

	let observations: [DocumentObservation]
	do {
		observations = try await request.perform(on: session.image, orientation: session.orientation)
	} catch {
		try Task.checkCancellation()
		throw error
	}
	try Task.checkCancellation()

	return
		observations
		.map { renderContainerMarkdown($0.document) }
		.filter { !$0.isEmpty }
		.joined(separator: "\n\n")
}

private struct StructuredBlock {
	let box: CGRect
	let content: String
}

@available(macOS 26.0, *)
private func renderContainerMarkdown(_ container: DocumentObservation.Container) -> String {
	var structured: [StructuredBlock] = []

	for table in container.tables {
		let rendered = renderTableMarkdown(table)
		if !rendered.isEmpty {
			structured.append(StructuredBlock(box: table.boundingRegion.boundingBox.cgRect, content: rendered))
		}
	}

	for list in container.lists {
		let rect = list.boundingRegion.boundingBox.cgRect
		let center = CGPoint(x: rect.midX, y: rect.midY)
		if structured.contains(where: { $0.box.contains(center) }) {
			continue
		}
		let rendered = renderListMarkdown(list)
		if !rendered.isEmpty {
			structured.append(StructuredBlock(box: rect, content: rendered))
		}
	}

	if let title = container.title {
		let rect = title.boundingRegion.boundingBox.cgRect
		let center = CGPoint(x: rect.midX, y: rect.midY)
		if !structured.contains(where: { $0.box.contains(center) }) {
			let text = normalizeText(title.transcript)
			if !text.isEmpty {
				structured.append(StructuredBlock(box: rect, content: "# \(text)"))
			}
		}
	}

	// Walk `container.paragraphs` in Vision's own reading order (which preserves
	// multi-column flow). The first paragraph falling inside a title, table, or
	// list emits that structured block in place; subsequent paragraphs inside
	// the same block are skipped so cells/items are never duplicated.
	var emittedStructured: Set<Int> = []
	var output: [String] = []
	for paragraph in container.paragraphs {
		let rect = paragraph.boundingRegion.boundingBox.cgRect
		let center = CGPoint(x: rect.midX, y: rect.midY)
		if let matchIndex = structured.firstIndex(where: { $0.box.contains(center) }) {
			if emittedStructured.insert(matchIndex).inserted {
				output.append(structured[matchIndex].content)
			}
			continue
		}
		let text = normalizeText(paragraph.transcript)
		if !text.isEmpty {
			output.append(text)
		}
	}

	// Emit any structured block that had no overlapping paragraph.
	for (index, block) in structured.enumerated() where !emittedStructured.contains(index) {
		output.append(block.content)
	}

	if output.isEmpty {
		return normalizeText(container.text.transcript)
	}
	return output.joined(separator: "\n\n")
}

@available(macOS 26.0, *)
private func renderTableMarkdown(_ table: DocumentObservation.Container.Table) -> String {
	guard !table.rows.isEmpty else { return "" }
	let maxColumnIndex = table.rows.flatMap { $0 }.map(\.columnRange.upperBound).max() ?? -1
	let columnCount = max(table.columns.count, maxColumnIndex + 1)
	guard columnCount > 0 else { return "" }

	func formatRow(_ cells: [DocumentObservation.Container.Table.Cell]) -> String {
		var rendered = Array(repeating: "", count: columnCount)
		for cell in cells {
			let column = cell.columnRange.lowerBound
			guard column >= 0, column < columnCount else { continue }
			let escaped = escapeTableCell(cell.content.text.transcript)
			if rendered[column].isEmpty {
				rendered[column] = escaped
			} else if !escaped.isEmpty {
				rendered[column] += " " + escaped
			}
		}
		return "| " + rendered.joined(separator: " | ") + " |"
	}

	var lines: [String] = []
	lines.append(formatRow(table.rows[0]))
	lines.append("| " + Array(repeating: "---", count: columnCount).joined(separator: " | ") + " |")
	for row in table.rows.dropFirst() {
		lines.append(formatRow(row))
	}
	return lines.joined(separator: "\n")
}

@available(macOS 26.0, *)
private func renderListMarkdown(_ list: DocumentObservation.Container.List) -> String {
	list.items
		.compactMap { item -> String? in
			let raw = normalizeText(item.content.text.transcript)
			guard !raw.isEmpty else { return nil }
			if raw.hasPrefix("- ") || raw.hasPrefix("* ") || raw.hasPrefix("+ ") {
				return raw
			}
			if raw.first?.isNumber == true, let dot = raw.firstIndex(of: "."), raw.index(after: dot) < raw.endIndex, raw[raw.index(after: dot)] == " " {
				return raw
			}
			let stripped = raw.drop(while: { "•◦▪▫‣⁃".contains($0) }).trimmingCharacters(in: .whitespaces)
			guard !stripped.isEmpty else { return nil }
			return "- \(stripped)"
		}
		.joined(separator: "\n")
}

private func normalizeText(_ text: String) -> String {
	text
		.split(whereSeparator: \.isNewline)
		.map { $0.trimmingCharacters(in: .whitespaces) }
		.filter { !$0.isEmpty }
		.joined(separator: " ")
}

func escapeTableCell(_ text: String) -> String {
	normalizeText(text)
		.replacingOccurrences(of: "\\", with: "\\\\")
		.replacingOccurrences(of: "|", with: "\\|")
}
