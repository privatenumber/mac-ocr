import ArgumentParser
import Darwin
import Foundation
import MacOcrCore

extension OCRStrategy: ExpressibleByArgument {
	public init?(argument: String) {
		self.init(rawValue: argument)
	}
}

public struct SearchablePDFCommand: AsyncParsableCommand {
	struct OutputExists: LocalizedError {
		let path: String
		var errorDescription: String? { "Output already exists: \(path)" }
	}

	public static let configuration = CommandConfiguration(
		commandName: "searchable-pdf",
		abstract: "Create a PDF with an invisible, selectable OCR text layer.",
		discussion: """
			Writes a PDF that looks identical to the source but whose text is \
			selectable and searchable. Works on PDFs and images.

			# Add a text layer to a scan (writes scan.ocr.pdf beside it)
			mac-ocr searchable-pdf scan.pdf

			# Process many PDFs (each writes <name>.ocr.pdf)
			mac-ocr searchable-pdf *.pdf

			# Turn an image into a one-page searchable PDF
			mac-ocr searchable-pdf photo.jpg

			# Write to a directory or a [name] template
			mac-ocr searchable-pdf scan.pdf -o out/
			mac-ocr searchable-pdf scan.pdf -o '[name]-ocr.pdf'

			# Pipe in from stdin and out to stdout
			cat scan.pdf | mac-ocr searchable-pdf - -o - > scan.ocr.pdf

			# Combine several inputs into one PDF (in argument order)
			mac-ocr searchable-pdf --merge -o doc.pdf page1.jpg page2.jpg

			# OCR every page, including ones that already have text
			mac-ocr searchable-pdf scan.pdf --ocr-all-pages

			By default each input is written next to it as [name].ocr.pdf. A single \
			fixed path or - (stdout) takes only one input unless --merge is passed; \
			use a directory or a [name] template for multiple per-input outputs.
			"""
	)

	public init() {}

	@Argument(help: "Image or PDF paths to process. Use - for stdin.")
	var files: [String] = []

	@Option(
		name: [.customShort("o"), .long],
		help: "Output path, [name] template, directory, or - for stdout. Default: [name].ocr.pdf next to each input."
	)
	var output: String?

	@Option(name: .long, help: .hidden)
	var outputFile: String?

	@Flag(name: .long, help: "Fail instead of replacing an existing output file.")
	var noOverwrite = false

	@Flag(
		name: .long,
		help: "OCR every page, including pages that already have selectable text (skipped by default). Existing digital text may appear twice in copy/search."
	)
	var ocrAllPages = false

	@Flag(
		name: .long,
		help: "Merge inputs into one searchable PDF in argument order. Requires -o <file.pdf> or -o -."
	)
	var merge = false

	@Option(
		name: .long,
		help: "Visible image layer quality for image inputs (0.0–1.0). OCR still uses the original full-resolution image. PDF inputs are not recompressed."
	)
	var imageQuality: Double?

	@Option(
		name: .long,
		help: "DPI to use for image input page sizing (36–2400). OCR still uses the original full-resolution image. PDF inputs are unaffected."
	)
	var imagePageDpi: Double?

	@Option(
		name: .long,
		help: "Maximum DPI for the visible image layer of image inputs (36–2400). OCR and page size are unaffected. PDF inputs are not downsampled."
	)
	var imageDownsampleDpi: Double?

	@OptionGroup var recognition: RecognitionOptions

	@Option(name: .long, help: "OCR strategy for searchable PDFs: auto, standard, or partitioned. (default: auto)")
	var ocrStrategy: OCRStrategy = .auto

	@Option(name: .long, help: "PDF rendering DPI for OCR: 'auto' (default) or an integer 72–600.")
	var pdfDpi: String = "auto"

	@Option(name: .long, help: "Region of interest as x,y,w,h in normalized coordinates (0-1, top-left origin).")
	var roi: String?

	public func validate() throws {
		if noOverwrite, output == "-" {
			throw ValidationError("--no-overwrite requires file output.")
		}
		try validatePdfDpi(pdfDpi)
		try imageQuality?.requireUnitInterval(name: "--image-quality")
		try imagePageDpi?.requireDPI(name: "--image-page-dpi")
		try imageDownsampleDpi?.requireDPI(name: "--image-downsample-dpi")
		if debugEnabled, output == "-" {
			throw ValidationError("MAC_OCR_DEBUG=1 requires file PDF output; -o - is not supported.")
		}
		if let roi {
			_ = try parseRegionOfInterest(roi)
		}
		if ocrStrategy == .partitioned, roi != nil {
			throw ValidationError("--ocr-strategy partitioned cannot be combined with --roi. Use --ocr-strategy auto or standard.")
		}
		// Validate output routing up front so large PDFs/URLs aren't rendered
		// only to fail at write time.
		try validateOutputRouting()
	}

	public func run() async throws {
		let sources = resolveImageSources(files: files)
		if sources.isEmpty {
			throw CleanExit.helpRequest(self)
		}
		let options = try recognition.buildOCROptions(regionOfInterest: try roi.map(parseRegionOfInterest))
		let pdfDpi = MacOcrCLI.resolvedPdfDpi(pdfDpi)
		let pdfPassword = resolvePdfPassword(recognition.password)

		if merge {
			try await runMerged(
				sources: sources,
				options: options,
				pdfDpi: pdfDpi,
				pdfPassword: pdfPassword
			)
			return
		}

		// stdout: a single combined-free input straight to the pipe. Progress is
		// written to stderr only, so the piped PDF bytes are never corrupted.
		if output == "-" {
			let reporter = ProgressReporter(name: progressLabel(for: sources[0]))
			let data = try await SearchablePDF.render(
				source: sources[0], options: options, pdfDpi: pdfDpi, password: pdfPassword,
				ocrAllPages: ocrAllPages,
				imageQuality: imageQuality,
				imagePageDpi: imagePageDpi,
				imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy,
				onWarning: { reporter.warning($0) },
				onProgress: { reporter.update(done: $0, total: $1) }
			)
			FileHandle.standardOutput.write(data)
			reporter.finish(outputPath: nil)
			return
		}

		// Per-input: render each source and write to its resolved path. A failing
		// input is reported and the batch continues (fail-soft, like the OCR
		// path); the run exits non-zero if any input failed.
		let mode = try resolvedOutputMode()
		var errorSink = ErrorSink()
		for (index, source) in sources.enumerated() {
			let label =
				sources.count > 1
				? "[\(index + 1)/\(sources.count)] \(progressLabel(for: source))"
				: progressLabel(for: source)
			let reporter = ProgressReporter(name: label)
			do {
				let path = try resolveOutputPath(
					mode: mode,
					sourcePath: outputSourcePath(for: source),
					page: 1,
					pageCount: 1,
					outputExtension: ".pdf"
				)
				try await writeStagedFile(path: path) { tempURL, debugOptions in
					try await SearchablePDF.write(
						source: source, to: tempURL, options: options, pdfDpi: pdfDpi, password: pdfPassword,
						ocrAllPages: ocrAllPages,
						imageQuality: imageQuality,
						imagePageDpi: imagePageDpi,
						imageDownsampleDpi: imageDownsampleDpi,
						ocrStrategy: ocrStrategy,
						debugOptions: debugOptions,
						onWarning: { reporter.warning($0) },
						onProgress: { reporter.update(done: $0, total: $1) }
					)
				}
				reporter.finish(outputPath: path)
			} catch let error as OutputExists where sources.count == 1 {
				throw error
			} catch {
				// ErrorSink clears the transient counter line itself before
				// printing, so the error never appends to it.
				errorSink.report(error)
			}
		}
		if errorSink.hadError {
			throw BatchRunFailure()
		}
	}

	private func runMerged(
		sources: [ImageSource],
		options: OCROptions,
		pdfDpi: Int?,
		pdfPassword: String?
	) async throws {
		let outputPath = output == "-" ? nil : try resolvedMergeOutputPath()
		let reporter = ProgressReporter(name: output == "-" ? "merged searchable PDF" : output ?? "merged searchable PDF")
		if output == "-" {
			let data = try await SearchablePDF.renderMerged(
				sources: sources,
				options: options,
				pdfDpi: pdfDpi,
				password: pdfPassword,
				ocrAllPages: ocrAllPages,
				imageQuality: imageQuality,
				imagePageDpi: imagePageDpi,
				imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy,
				onWarning: { reporter.warning($0) },
				onProgress: { reporter.update(done: $0, total: $1) }
			)
			FileHandle.standardOutput.write(data)
			reporter.finish(outputPath: nil)
			return
		}

		guard let path = outputPath else {
			preconditionFailure("merge output path is resolved before rendering")
		}
		try await writeStagedFile(path: path) { tempURL, debugOptions in
			try await SearchablePDF.writeMerged(
				sources: sources,
				to: tempURL,
				options: options,
				pdfDpi: pdfDpi,
				password: pdfPassword,
				ocrAllPages: ocrAllPages,
				imageQuality: imageQuality,
				imagePageDpi: imagePageDpi,
				imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy,
				debugOptions: debugOptions,
				onWarning: { reporter.warning($0) },
				onProgress: { reporter.update(done: $0, total: $1) }
			)
		}
		reporter.finish(outputPath: path)
	}

	func writeStagedFile(
		path: String,
		write: (URL, SearchablePDF.DebugOptions?) async throws -> Void
	) async throws {
		try ensureParentDirectory(forFile: path)
		let outputURL = URL(fileURLWithPath: path)
		let tempURL = outputURL.deletingLastPathComponent().appendingPathComponent(
			".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp"
		)
		let debugOutput = debugOutput(forPDFPath: path)
		defer { try? FileManager.default.removeItem(at: tempURL) }
		defer { debugOutput.map(removeTempDebugOutput) }
		try await write(tempURL, debugOutput?.options)
		try publish(tempURL, to: outputURL)
		try debugOutput.map(commitDebugOutput)
	}

	private struct DebugOutput {
		let finalURL: URL
		let tempURL: URL

		var options: SearchablePDF.DebugOptions {
			SearchablePDF.DebugOptions(jsonlURL: tempURL)
		}
	}

	private var debugEnabled: Bool {
		guard let value = ProcessInfo.processInfo.environment["MAC_OCR_DEBUG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
			!value.isEmpty
		else {
			return false
		}
		switch value.lowercased() {
		case "0", "false", "no", "off":
			return false
		default:
			return true
		}
	}

	private func debugOutput(forPDFPath path: String) -> DebugOutput? {
		guard debugEnabled else { return nil }
		let finalURL = debugSidecarURL(forPDFPath: path)
		let tempURL = finalURL.deletingLastPathComponent().appendingPathComponent(
			".\(finalURL.lastPathComponent).\(UUID().uuidString).tmp"
		)
		return DebugOutput(finalURL: finalURL, tempURL: tempURL)
	}

	private func debugSidecarURL(forPDFPath path: String) -> URL {
		URL(fileURLWithPath: normalizedFilePath(path)).deletingPathExtension().appendingPathExtension("jsonl")
	}

	private func normalizedFilePath(_ path: String) -> String {
		URL(fileURLWithPath: path).standardizedFileURL.path
	}

	private func removeTempDebugOutput(_ debugOutput: DebugOutput) {
		try? FileManager.default.removeItem(at: debugOutput.tempURL)
	}

	private func commitDebugOutput(_ debugOutput: DebugOutput) throws {
		try publish(debugOutput.tempURL, to: debugOutput.finalURL)
	}

	private func publish(_ tempURL: URL, to outputURL: URL) throws {
		let result =
			noOverwrite
			? renamex_np(tempURL.path, outputURL.path, UInt32(RENAME_EXCL))
			: rename(tempURL.path, outputURL.path)
		guard result == 0 else {
			let code = POSIXErrorCode(rawValue: errno) ?? .EIO
			if code == .EEXIST, noOverwrite {
				throw OutputExists(path: outputURL.path)
			}
			throw POSIXError(code)
		}
	}

	/// The per-input output mode. The default and directory forms resolve to a
	/// `[name].ocr.pdf` template (replace-extension naming); `[…]` templates pass
	/// through; a bare path is a single static file. (`-o -` for stdout is
	/// handled separately.)
	private func resolvedOutputMode() throws -> OutputMode {
		if let outputFile { return .static(outputFile) }
		guard let output else {
			return .template(try OutputTemplate(template: "[dir]/[name].ocr.pdf"))
		}
		switch try parseOutputValue(output) {
		case .directory(let directory):
			let base = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
			return .template(try OutputTemplate(template: "\(base)/[name].ocr.pdf"))
		case let mode:
			return mode
		}
	}

	private func validateOutputRouting() throws {
		if outputFile != nil {
			guard output == nil else { throw ValidationError("--output-file cannot be combined with -o") }
			guard merge || files.count == 1 else { throw ValidationError("--output-file requires exactly one input") }
		}
		let multipleInputs = resolveImageSources(files: files).count > 1
		if merge {
			try validateMergedOutputRouting()
			return
		}

		if output == "-" {
			if multipleInputs {
				throw ValidationError(
					"`-o -` writes one PDF to stdout and takes a single input. For multiple inputs use a directory (e.g. -o out/) or a [name] template (e.g. -o '[name].ocr.pdf')."
				)
			}
			if FileHandle.standardOutput.isTerminal {
				throw ValidationError(
					"Refusing to write a PDF to the terminal. Pass -o <file.pdf>, -o <dir>/, or redirect stdout (-o -)."
				)
			}
			return
		}

		let mode: OutputMode
		do {
			mode = try resolvedOutputMode()
		} catch let error as MessageError {
			throw ValidationError(error.message)
		}

		if case .static = mode, multipleInputs {
			throw ValidationError(
				"A single output path can't hold multiple inputs. Use a directory (e.g. -o out/) or a [name] template (e.g. -o '[name].ocr.pdf')."
			)
		}
		try validateOutputModeSupportsSources(mode, files: files)
		try validateNoOutputCollisions(mode: mode)
		try validateNoDebugOutputCollisions(mode: mode)
	}

	private func validateMergedOutputRouting() throws {
		let sources = resolveImageSources(files: files)
		if sources.contains(.stdin) {
			throw ValidationError("`--merge` does not support stdin input. Pass file paths in the desired page order.")
		}
		guard let output = outputFile ?? output else {
			throw ValidationError("`--merge` requires -o <file.pdf> or -o -.")
		}
		if outputFile == nil && output == "-" {
			if FileHandle.standardOutput.isTerminal {
				throw ValidationError(
					"Refusing to write a PDF to the terminal. Pass -o <file.pdf>, or redirect stdout (-o -)."
				)
			}
			return
		}

		let mode: OutputMode
		try validateOutputModeSupportsSources(.static(output), files: files)
		do {
			mode = try outputFile.map { OutputMode.static($0) } ?? parseOutputValue(output)
		} catch let error as MessageError {
			throw ValidationError(error.message)
		}
		switch mode {
		case .static(let path):
			let inputPathKeys = inputPathCollisionKeys(for: sources)
			try validateOutputPathsForCommand([path], inputPathKeys: inputPathKeys)
			try validateDebugSidecarDoesNotReplacePDF(path, inputPathKeys: inputPathKeys)
			return
		case .directory:
			throw ValidationError("`--merge` writes one PDF and does not support directory output. Pass -o <file.pdf> or -o -.")
		case .template:
			throw ValidationError("`--merge` writes one PDF and does not support output templates. Pass -o <file.pdf> or -o -.")
		case .off:
			preconditionFailure("parseOutputValue never returns .off")
		}
	}

	private func validateNoDebugOutputCollisions(mode: OutputMode) throws {
		guard debugEnabled else { return }
		let sources = resolveImageSources(files: files)
		let pdfPaths = try resolvedOutputPaths(mode: mode, sources: sources)

		let pdfPathSet = Set(pdfPaths.map(outputCollisionKey))
		var sidecarPaths: Set<String> = []
		var sidecarOutputPaths: [String] = []
		for path in pdfPaths {
			let sidecarPath = debugSidecarURL(forPDFPath: path).path
			if outputFile != nil, case .file(let inputPath) = sources[0] {
				try validateDebugSidecarPreservesInput(inputPath, sidecarPath: sidecarPath)
			}
			sidecarOutputPaths.append(sidecarPath)
			let sidecarKey = outputCollisionKey(sidecarPath)
			if sidecarKey == outputCollisionKey(path) || pdfPathSet.contains(sidecarKey) {
				throw ValidationError("MAC_OCR_DEBUG=1 sidecar '\(sidecarPath)' would overwrite a PDF output. Use a .pdf output path.")
			}
			if sidecarPaths.contains(sidecarKey) {
				throw ValidationError("MAC_OCR_DEBUG=1 produces duplicate sidecar output '\(sidecarPath)'. Use distinct PDF output paths.")
			}
			sidecarPaths.insert(sidecarKey)
		}
		try validateOutputPathsForCommand(sidecarOutputPaths, inputPathKeys: inputPathCollisionKeys(for: sources))
	}

	/// The Node file route preserves its input even when debug output is enabled.
	private func validateDebugSidecarPreservesInput(_ inputPath: String, sidecarPath: String) throws {
		var inputInfo = stat()
		guard stat(inputPath, &inputInfo) == 0 else {
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}
		var sidecarInfo = stat()
		guard stat(sidecarPath, &sidecarInfo) == 0 else {
			if errno == ENOENT { return }
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}
		if inputInfo.st_dev == sidecarInfo.st_dev, inputInfo.st_ino == sidecarInfo.st_ino {
			throw ValidationError("MAC_OCR_DEBUG=1 sidecar '\(sidecarPath)' would overwrite the input file.")
		}
	}

	private func validateDebugSidecarDoesNotReplacePDF(_ path: String, inputPathKeys: Set<String>) throws {
		guard debugEnabled else { return }
		let sidecarPath = debugSidecarURL(forPDFPath: path).path
		if outputCollisionKey(sidecarPath) == outputCollisionKey(path) {
			throw ValidationError("MAC_OCR_DEBUG=1 sidecar '\(sidecarPath)' would overwrite the PDF output. Use a .pdf output path.")
		}
		try validateOutputPathsForCommand([sidecarPath], inputPathKeys: inputPathKeys)
	}

	private func validateOutputPathsForCommand(_ outputPaths: [String], inputPathKeys: Set<String>) throws {
		do {
			try validateOutputPathsDoNotReplaceInputs(outputPaths, inputPathKeys: inputPathKeys)
		} catch let error as MessageError {
			throw ValidationError(error.message)
		}
	}

	private func resolvedMergeOutputPath() throws -> String {
		if let outputFile { return outputFile }
		guard let output, output != "-" else {
			throw MessageError("--merge requires a fixed output path")
		}
		switch try parseOutputValue(output) {
		case .static(let path):
			return path
		case .directory:
			throw MessageError("--merge does not support directory output")
		case .template:
			throw MessageError("--merge does not support output templates")
		case .off:
			preconditionFailure("parseOutputValue never returns .off")
		}
	}

	private func resolvedOutputPaths(mode: OutputMode, sources: [ImageSource]) throws -> [String] {
		try sources.map { source in
			do {
				return try resolveOutputPath(
					mode: mode,
					sourcePath: outputSourcePath(for: source),
					page: 1,
					pageCount: 1,
					outputExtension: ".pdf"
				)
			} catch let error as MessageError {
				throw ValidationError(error.message)
			}
		}
	}

	/// Reject input sets where two sources resolve to the same output path.
	/// Each input is written to its own PDF, so a collision would silently
	/// overwrite an earlier result. The OCR analysis path guards the same way;
	/// running this in `validate()` fails fast (exit 64) before any rendering
	/// rather than losing data mid-batch.
	private func validateNoOutputCollisions(mode: OutputMode) throws {
		let sources = resolveImageSources(files: files)
		let paths = try resolvedOutputPaths(mode: mode, sources: sources)
		try validateOutputPathsForCommand(paths, inputPathKeys: inputPathCollisionKeys(for: sources))
		guard sources.count > 1 else { return }

		var seen: [String: ImageSource] = [:]
		for (source, path) in zip(sources, paths) {
			let key = outputCollisionKey(path)
			if let previous = seen[key] {
				throw ValidationError(
					"'\(previous.displayName)' and '\(source.displayName)' both resolve to the same output '\(path)'. "
						+ "Searchable PDFs are written one per input and would overwrite each other — give them distinct outputs "
						+ "(e.g. process each directory separately, or use a fixed -o path for a single input)."
				)
			}
			seen[key] = source
		}
	}

}
