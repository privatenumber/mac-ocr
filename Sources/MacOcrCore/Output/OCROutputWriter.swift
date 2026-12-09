import Foundation

// MARK: - JSON Encoders

private let compactEncoder: JSONEncoder = {
	let encoder = JSONEncoder()
	encoder.outputFormatting = [.sortedKeys]
	return encoder
}()

private let prettyEncoder: JSONEncoder = {
	let encoder = JSONEncoder()
	encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
	return encoder
}()

func encodeJSONLine<Value: Encodable>(_ value: Value) throws -> String {
	let data = try compactEncoder.encode(value)
	return String(data: data, encoding: .utf8) ?? "{}"
}

func encodeJSONArray<Value: Encodable>(_ values: [Value]) throws -> String {
	let data = try prettyEncoder.encode(values)
	return String(data: data, encoding: .utf8) ?? "[]"
}

// MARK: - PageResult

/// Flat JSON envelope emitted for each OCR'd page: merges `OCRResult` fields
/// (`text`, `observations`) alongside shared page metadata (`source`, `page`,
/// `pageCount`, `width`, `height`).
struct PageResult: Encodable {
	let source: ImageSource
	let page: Int
	let pageCount: Int
	let width: Int
	let height: Int
	let result: OCRResult

	private enum CommonKeys: String, CodingKey {
		case source, page, pageCount, width, height
	}

	func encode(to encoder: any Encoder) throws {
		try result.encode(to: encoder)
		var container = encoder.container(keyedBy: CommonKeys.self)
		try container.encode(source, forKey: .source)
		try container.encode(page, forKey: .page)
		try container.encode(pageCount, forKey: .pageCount)
		try container.encode(width, forKey: .width)
		try container.encode(height, forKey: .height)
	}

	var displayLabel: String {
		let base = source.displayName
		return pageCount > 1 ? "\(base) (page \(page)/\(pageCount))" : base
	}
}

// MARK: - OCROutputWriter

/// Formats and writes OCR page results to stdout or files (`text`, `json`, `jsonl`).
/// Invoked serially by `BatchRunner`, so no actor isolation is needed.
public final class OCROutputWriter {
	private let format: OutputFormat
	private let outputMode: OutputMode
	private let hasMultipleSources: Bool
	private let inputPathKeys: Set<String>
	private var firstEmit = true
	private var jsonBuffer: [PageResult] = []
	private var writeBuffer: [PageResult] = []
	/// Output-collision keys (see `outputCollisionKey`) of paths already written.
	private var writtenPaths: Set<String> = []

	public init(
		format: OutputFormat,
		outputMode: OutputMode,
		totalSources: Int,
		inputPathKeys: Set<String> = []
	) throws {
		if case .static = outputMode, totalSources > 1 {
			throw UsageError(
				"-o / --output with a fixed path cannot be used with multiple sources — use a directory or a template for batch output"
			)
		}
		self.format = format
		self.outputMode = outputMode
		self.hasMultipleSources = totalSources > 1
		self.inputPathKeys = inputPathKeys
	}

	public func emit(
		_ result: OCRResult,
		source: ImageSource,
		page: Int,
		pageCount: Int,
		width: Int,
		height: Int
	) throws {
		let entry = PageResult(
			source: source,
			page: page,
			pageCount: pageCount,
			width: width,
			height: height,
			result: result
		)

		guard case .off = outputMode else {
			writeBuffer.append(entry)
			return
		}

		let showHeaders = hasMultipleSources || pageCount > 1
		switch format {
		case .text, .markdown:
			if showHeaders {
				if !firstEmit { print("") }
				print("==> \(entry.displayLabel) <==")
			}
			if !result.text.isEmpty {
				print(result.text)
			}
			firstEmit = false
		case .jsonl:
			print(try encodeJSONLine(entry))
		case .json:
			jsonBuffer.append(entry)
		}
	}

	public func finishSource(loader: ImageLoader) throws {
		guard !writeBuffer.isEmpty else { return }
		let entries = writeBuffer
		writeBuffer = []
		let files = try resolveOutputFiles(
			loader: loader,
			entries: entries,
			format: format,
			outputMode: outputMode
		)
		try validateOutputPathsDoNotReplaceInputs(files.map(\.path), inputPathKeys: inputPathKeys)
		var batchKeys: Set<String> = []
		for file in files {
			let key = outputCollisionKey(file.path)
			if writtenPaths.contains(key) || batchKeys.contains(key) {
				throw MessageError(
					"Output template produces the same path '\(file.path)' for multiple inputs. "
						+ "Include per-input placeholders like [name] or [page] to differentiate outputs."
				)
			}
			batchKeys.insert(key)
		}
		for file in files {
			try ensureParentDirectory(forFile: file.path)
			try file.content.write(toFile: file.path, atomically: true, encoding: .utf8)
		}
		writtenPaths.formUnion(batchKeys)
	}

	public func finish() throws {
		guard !jsonBuffer.isEmpty else {
			if format == .json, case .off = outputMode {
				print("[]")
			}
			return
		}
		print(try encodeJSONArray(jsonBuffer))
		jsonBuffer = []
	}
}

// MARK: - File resolution

struct OutputFile {
	let path: String
	let content: String
}

func resolveOutputFiles(
	loader: ImageLoader,
	entries: [PageResult],
	format: OutputFormat,
	outputMode: OutputMode
) throws -> [OutputFile] {
	let fileExtension: String
	switch format {
	case .json: fileExtension = ".json"
	case .jsonl: fileExtension = ".jsonl"
	case .markdown: fileExtension = ".md"
	case .text: fileExtension = ".txt"
	}

	if case .template(let template) = outputMode, template.referencesPageNumber {
		return try entries.map { entry in
			let outputPath = try resolveOutputPath(
				mode: outputMode,
				sourcePath: loader.sourcePath,
				page: entry.page,
				pageCount: entry.pageCount,
				outputExtension: fileExtension
			)
			let content: String
			switch format {
			case .json:
				content = try encodeJSONArray([entry]) + "\n"
			case .jsonl:
				content = try encodeJSONLine(entry) + "\n"
			case .text, .markdown:
				content = entry.result.text.isEmpty ? "" : entry.result.text + "\n"
			}
			return OutputFile(path: outputPath, content: content)
		}
	}

	let consolidatedPageCount: Int
	if case .template = outputMode {
		consolidatedPageCount = entries.first?.pageCount ?? 1
	} else {
		consolidatedPageCount = 1
	}
	let outputPath = try resolveOutputPath(
		mode: outputMode,
		sourcePath: loader.sourcePath,
		page: 1,
		pageCount: consolidatedPageCount,
		outputExtension: fileExtension
	)
	let content: String
	switch format {
	case .json:
		content = try encodeJSONArray(entries) + "\n"
	case .jsonl:
		content = try entries.map { try encodeJSONLine($0) }.joined(separator: "\n") + "\n"
	case .markdown:
		content = entries.map(\.result.text).filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
	case .text:
		content = entries.map(\.result.text).joined(separator: "\n") + "\n"
	}
	return [OutputFile(path: outputPath, content: content)]
}
