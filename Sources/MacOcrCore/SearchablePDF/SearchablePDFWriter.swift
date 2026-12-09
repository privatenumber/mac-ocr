import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO

/// Renders one or more image/PDF sources into a searchable PDF whose pages show
/// the original content with an invisible, selectable OCR text layer on top.
public enum SearchablePDF {
	public struct DebugOptions: Sendable {
		public let jsonlURL: URL
		public let drawOverlay: Bool

		public init(jsonlURL: URL, drawOverlay: Bool = true) {
			self.jsonlURL = jsonlURL
			self.drawOverlay = drawOverlay
		}
	}

	public struct Warning: Sendable {
		public let message: String

		public init(message: String) {
			self.message = message
		}
	}

	// Internal so failure tests exercise the real renderer with a failing file writer.
	enum Destination {
		case memory
		case file(URL, writeBytes: PDFFileSink.Write = Darwin.write)
	}

	struct RenderConfig {
		let options: OCROptions
		let pdfDpi: Int?
		let password: String?
		let ocrAllPages: Bool
		let imageQuality: Double?
		let imagePageDpi: Double?
		let imageDownsampleDpi: Double?
		let ocrStrategy: OCRStrategy
		let debugOptions: DebugOptions?
		let onWarning: ((Warning) -> Void)?
		let onProgress: ((_ done: Int, _ total: Int) -> Void)?

		func validate() throws {
			try SearchablePDF.validateImageQuality(imageQuality)
			try SearchablePDF.validateImageDPI(imagePageDpi, name: "--image-page-dpi")
			try SearchablePDF.validateImageDPI(imageDownsampleDpi, name: "--image-downsample-dpi")
		}
	}

	/// Render a single source into a searchable PDF and return its bytes.
	public static func render(
		source: ImageSource,
		options: OCROptions,
		pdfDpi: Int?,
		password: String? = nil,
		ocrAllPages: Bool = false,
		imageQuality: Double? = nil,
		imagePageDpi: Double? = nil,
		imageDownsampleDpi: Double? = nil,
		ocrStrategy: OCRStrategy = .auto,
		debugOptions: DebugOptions? = nil,
		onWarning: ((Warning) -> Void)? = nil,
		onProgress: ((_ done: Int, _ total: Int) -> Void)? = nil
	) async throws -> Data {
		try await renderSource(
			source: source,
			destination: .memory,
			config: RenderConfig(
				options: options, pdfDpi: pdfDpi, password: password, ocrAllPages: ocrAllPages,
				imageQuality: imageQuality, imagePageDpi: imagePageDpi, imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy, debugOptions: debugOptions, onWarning: onWarning, onProgress: onProgress
			)
		)
	}

	/// Write one source directly to a file. The caller owns atomic publication.
	public static func write(
		source: ImageSource,
		to outputURL: URL,
		options: OCROptions,
		pdfDpi: Int?,
		password: String? = nil,
		ocrAllPages: Bool = false,
		imageQuality: Double? = nil,
		imagePageDpi: Double? = nil,
		imageDownsampleDpi: Double? = nil,
		ocrStrategy: OCRStrategy = .auto,
		debugOptions: DebugOptions? = nil,
		onWarning: ((Warning) -> Void)? = nil,
		onProgress: ((_ done: Int, _ total: Int) -> Void)? = nil
	) async throws {
		_ = try await renderSource(
			source: source,
			destination: .file(outputURL),
			config: RenderConfig(
				options: options, pdfDpi: pdfDpi, password: password, ocrAllPages: ocrAllPages,
				imageQuality: imageQuality, imagePageDpi: imagePageDpi, imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy, debugOptions: debugOptions, onWarning: onWarning, onProgress: onProgress
			)
		)
	}

	static func renderSource(
		source: ImageSource,
		destination: Destination,
		options: OCROptions,
		pdfDpi: Int?,
		password: String? = nil,
		ocrAllPages: Bool = false,
		imageQuality: Double? = nil,
		imagePageDpi: Double? = nil,
		imageDownsampleDpi: Double? = nil,
		ocrStrategy: OCRStrategy = .auto,
		debugOptions: DebugOptions? = nil,
		onWarning: ((Warning) -> Void)? = nil,
		onProgress: ((_ done: Int, _ total: Int) -> Void)? = nil
	) async throws -> Data {
		try await renderSource(
			source: source,
			destination: destination,
			config: RenderConfig(
				options: options, pdfDpi: pdfDpi, password: password, ocrAllPages: ocrAllPages,
				imageQuality: imageQuality, imagePageDpi: imagePageDpi, imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy, debugOptions: debugOptions, onWarning: onWarning, onProgress: onProgress
			)
		)
	}

	/// Render sources into one searchable PDF in the order they are passed.
	public static func renderMerged(
		sources: [ImageSource],
		options: OCROptions,
		pdfDpi: Int?,
		password: String? = nil,
		ocrAllPages: Bool = false,
		imageQuality: Double? = nil,
		imagePageDpi: Double? = nil,
		imageDownsampleDpi: Double? = nil,
		ocrStrategy: OCRStrategy = .auto,
		debugOptions: DebugOptions? = nil,
		onWarning: ((Warning) -> Void)? = nil,
		onProgress: ((_ done: Int, _ total: Int) -> Void)? = nil
	) async throws -> Data {
		try await renderMerged(
			sources: sources,
			destination: .memory,
			config: RenderConfig(
				options: options, pdfDpi: pdfDpi, password: password, ocrAllPages: ocrAllPages,
				imageQuality: imageQuality, imagePageDpi: imagePageDpi, imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy, debugOptions: debugOptions, onWarning: onWarning, onProgress: onProgress
			)
		)
	}

	public static func writeMerged(
		sources: [ImageSource],
		to outputURL: URL,
		options: OCROptions,
		pdfDpi: Int?,
		password: String? = nil,
		ocrAllPages: Bool = false,
		imageQuality: Double? = nil,
		imagePageDpi: Double? = nil,
		imageDownsampleDpi: Double? = nil,
		ocrStrategy: OCRStrategy = .auto,
		debugOptions: DebugOptions? = nil,
		onWarning: ((Warning) -> Void)? = nil,
		onProgress: ((_ done: Int, _ total: Int) -> Void)? = nil
	) async throws {
		_ = try await renderMerged(
			sources: sources,
			destination: .file(outputURL),
			config: RenderConfig(
				options: options, pdfDpi: pdfDpi, password: password, ocrAllPages: ocrAllPages,
				imageQuality: imageQuality, imagePageDpi: imagePageDpi, imageDownsampleDpi: imageDownsampleDpi,
				ocrStrategy: ocrStrategy, debugOptions: debugOptions, onWarning: onWarning, onProgress: onProgress
			)
		)
	}

	// MARK: - Core pipelines

	private static func renderSource(
		source: ImageSource,
		destination: Destination,
		config: RenderConfig
	) async throws -> Data {
		try config.validate()
		let producer = try await resolveProducer(source, config: config)
		let plans = try pagePlans(for: producer, displayName: source.displayName, ocrAllPages: config.ocrAllPages)

		if case .pdf(let document, _, let original) = producer, !plans.contains(where: \.needsOCR) {
			let pageCount = plans.count
			if let debugOptions = config.debugOptions {
				let debugWriter = try DebugWriter(options: debugOptions)
				defer { try? debugWriter.close() }
				try writeSkippedPDFDebugRecords(
					document: document,
					source: source,
					sourceIndex: 1,
					outputPageOffset: 0,
					outputPageCount: pageCount,
					config: config,
					writer: debugWriter
				)
			}
			config.onProgress?(0, pageCount)
			config.onProgress?(pageCount, pageCount)
			return try original.complete(to: destination)
		}

		let debugWriter = try config.debugOptions.map(DebugWriter.init(options:))
		defer { try? debugWriter?.close() }

		return try await render(to: destination) { context, checkError in
			try await appendSource(
				producer,
				config: config,
				plans: plans,
				into: context,
				checkError: checkError,
				debugContext: debugWriter.map {
					DebugContext(
						writer: $0,
						source: source,
						sourceIndex: 1,
						outputPageOffset: 0,
						outputPageCount: nil,
						config: config
					)
				},
				onProgress: config.onProgress
			)
		}
	}

	private static func renderMerged(
		sources: [ImageSource],
		destination: Destination,
		config: RenderConfig
	) async throws -> Data {
		try config.validate()
		guard !sources.isEmpty else {
			throw MessageError("No input sources were provided")
		}
		let debugWriter = try config.debugOptions.map(DebugWriter.init(options:))
		defer { try? debugWriter?.close() }

		return try await render(to: destination) { context, checkError in
			var plans: [MergeSourcePlan] = []
			plans.reserveCapacity(sources.count)
			for source in sources {
				plans.append(try await mergeSourcePlan(for: source, password: config.password))
			}
			let totalPages = plans.reduce(0) { $0 + $1.pageCount }
			config.onProgress?(0, totalPages)

			var completedBeforeSource = 0
			for (index, plan) in plans.enumerated() {
				try checkError()
				let producer = try await resolveProducer(plan: plan, config: config)
				let pagesWritten = try await appendSource(
					producer,
					config: config,
					plans: try pagePlans(for: producer, displayName: plan.source.displayName, ocrAllPages: config.ocrAllPages),
					into: context,
					checkError: checkError,
					debugContext: debugWriter.map {
						DebugContext(
							writer: $0,
							source: plan.source,
							sourceIndex: index + 1,
							outputPageOffset: completedBeforeSource,
							outputPageCount: totalPages,
							config: config
						)
					},
					onProgress: { done, _ in
						if done > 0 {
							config.onProgress?(completedBeforeSource + done, totalPages)
						}
					}
				)
				completedBeforeSource += pagesWritten
			}
			return completedBeforeSource
		}
	}

	/// Own the context through finalization, then close the destination. On error,
	/// cleanup must not replace the original recognition/rendering failure.
	private static func render(
		to destination: Destination,
		append: (CGContext, () throws -> Void) async throws -> Int
	) async throws -> Data {
		let data = NSMutableData()
		let sink: PDFFileSink?
		let consumer: CGDataConsumer?
		switch destination {
		case .memory:
			sink = nil
			consumer = CGDataConsumer(data: data as CFMutableData)
		case .file(let url, let writeBytes):
			sink = try PDFFileSink(url: url, writeBytes: writeBytes)
			consumer = sink?.consumer
		}
		var context = consumer.flatMap { CGContext(consumer: $0, mediaBox: nil, nil) }
		guard context != nil else {
			try? sink?.close()
			throw MessageError("Could not create PDF output context")
		}
		do {
			try sink?.checkError()
			let pages = try await append(context!, { try sink?.checkError() })
			guard pages > 0 else { throw MessageError("No pages were produced") }
			context?.closePDF()
			context = nil
			try sink?.close()
			return data as Data
		} catch {
			context?.closePDF()
			context = nil
			try? sink?.close()
			throw error
		}
	}

	// MARK: - Source resolution

	private enum PageProducer {
		case pdf(document: CGPDFDocument, reopen: () -> CGPDFDocument?, original: OriginalPDF)
		case image(ImagePage)
	}

	private enum OriginalPDF {
		case file(URL)
		case bytes(Data)

		func complete(to destination: Destination) throws -> Data {
			switch (self, destination) {
			case (.file(let input), .memory):
				return try Data(contentsOf: input)
			case (.bytes(let data), .memory):
				return data
			case (.file(let input), .file(let output, _)):
				// copyItem copies a terminal symlink itself, not its PDF contents.
				try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: output)
			case (.bytes(let data), .file(let output, _)):
				try data.write(to: output)
			}
			return Data()
		}
	}

	private struct MergeSourcePlan {
		let source: ImageSource
		let pageCount: Int
		let data: Data?
	}

	private struct PagePlan {
		let page: CGPDFPage
		let pageNumber: Int
		let displayBox: CGRect
		let drawingTransform: CGAffineTransform
		let needsOCR: Bool
	}

	private struct Unchecked<T>: @unchecked Sendable {
		let value: T
	}

	private static func mergeSourcePlan(for source: ImageSource, password: String?) async throws -> MergeSourcePlan {
		switch source {
		case .file(let path):
			let url = URL(fileURLWithPath: path)
			guard FileManager.default.fileExists(atPath: url.path) else {
				throw MessageError("No such file: \(path)")
			}
			guard isPDFFile(url: url) else {
				return MergeSourcePlan(source: source, pageCount: 1, data: nil)
			}
			guard let document = CGPDFDocument(url as CFURL) else {
				throw MessageError("Cannot read PDF: \(path)")
			}
			try unlockPDF(document, password: password, label: path)
			let pageCount = document.numberOfPages
			guard pageCount > 0 else {
				throw MessageError("PDF has no pages: \(path)")
			}
			return MergeSourcePlan(source: source, pageCount: pageCount, data: nil)

		case .url(let urlString):
			guard let remoteURL = URL(string: urlString) else {
				throw MessageError("Invalid URL: \(urlString)")
			}
			let data = try await fetchRemoteData(from: remoteURL, label: urlString)
			guard isPDFData(data) else {
				return MergeSourcePlan(source: source, pageCount: 1, data: data)
			}
			guard let provider = CGDataProvider(data: data as CFData),
				let document = CGPDFDocument(provider)
			else {
				throw MessageError("Cannot read PDF from \(urlString)")
			}
			try unlockPDF(document, password: password, label: urlString)
			let pageCount = document.numberOfPages
			guard pageCount > 0 else {
				throw MessageError("PDF has no pages: \(urlString)")
			}
			return MergeSourcePlan(source: source, pageCount: pageCount, data: data)

		case .stdin:
			throw MessageError("--merge does not support stdin input")
		}
	}

	private static func resolveProducer(plan: MergeSourcePlan, config: RenderConfig) async throws -> PageProducer {
		if let data = plan.data {
			return try producer(fromData: data, label: plan.source.displayName, config: config)
		}
		return try await resolveProducer(plan.source, config: config)
	}

	private static func resolveProducer(_ source: ImageSource, config: RenderConfig) async throws -> PageProducer {
		switch source {
		case .file(let path):
			let url = URL(fileURLWithPath: path)
			guard FileManager.default.fileExists(atPath: url.path) else {
				throw MessageError("No such file: \(path)")
			}
			if isPDFFile(url: url) {
				guard let document = CGPDFDocument(url as CFURL) else {
					throw MessageError("Cannot read PDF: \(path)")
				}
				try unlockPDF(document, password: config.password, label: path)
				let password = config.password
				return .pdf(
					document: document,
					reopen: {
						let reopened = CGPDFDocument(url as CFURL)
						reopened.map { unlockReopenedPDF($0, password: password) }
						return reopened
					},
					original: .file(url)
				)
			}
			guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
				throw MessageError("Cannot read image: \(path)")
			}
			return .image(try imagePage(from: imageSource, label: path, config: config))

		case .url(let urlString):
			guard let remoteURL = URL(string: urlString) else {
				throw MessageError("Invalid URL: \(urlString)")
			}
			let data = try await fetchRemoteData(from: remoteURL, label: urlString)
			return try producer(fromData: data, label: urlString, config: config)

		case .stdin:
			let data = try readAllStandardInput()
			guard !data.isEmpty else {
				throw MessageError("No data received on stdin")
			}
			return try producer(fromData: data, label: "stdin", config: config)
		}
	}

	private static func producer(fromData data: Data, label: String, config: RenderConfig) throws -> PageProducer {
		if isPDFData(data) {
			guard let provider = CGDataProvider(data: data as CFData),
				let document = CGPDFDocument(provider)
			else {
				throw MessageError("Cannot read PDF from \(label)")
			}
			try unlockPDF(document, password: config.password, label: label)
			let password = config.password
			return .pdf(
				document: document,
				reopen: {
					let reopened = CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)
					reopened.map { unlockReopenedPDF($0, password: password) }
					return reopened
				},
				original: .bytes(data)
			)
		}
		guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else {
			throw MessageError("Cannot read image from \(label)")
		}
		return .image(try imagePage(from: imageSource, label: label, config: config))
	}

	private static func pagePlans(for producer: PageProducer, displayName: String, ocrAllPages: Bool) throws -> [PagePlan] {
		guard case .pdf(let document, _, _) = producer else { return [] }
		let pageCount = document.numberOfPages
		guard pageCount > 0 else { throw MessageError("PDF has no pages: \(displayName)") }
		return try (1...pageCount).map { pageNumber in
			guard let page = document.page(at: pageNumber) else {
				throw MessageError("Could not load PDF page \(pageNumber)")
			}
			let displayBox = displayBox(for: page)
			return PagePlan(
				page: page,
				pageNumber: pageNumber,
				displayBox: displayBox,
				drawingTransform: page.getDrawingTransform(.cropBox, rect: displayBox, rotate: 0, preserveAspectRatio: false),
				needsOCR: ocrAllPages || !pageHasTextLayer(page)
			)
		}
	}

	private static func appendSource(
		_ producer: PageProducer,
		config: RenderConfig,
		plans: [PagePlan],
		into context: CGContext,
		checkError: () throws -> Void,
		debugContext: DebugContext?,
		onProgress: ((_ done: Int, _ total: Int) -> Void)?
	) async throws -> Int {
		let collectDebug = debugContext != nil

		switch producer {
		case .pdf(let document, let reopen, _):
			let pageCount = document.numberOfPages
			let renderDocument = reopen()
			let fallbackColorSpace = CGColorSpaceCreateDeviceRGB()

			func startRender(planIndex: Int) -> Task<Unchecked<CGImage>, any Error>? {
				guard let renderDocument, plans[planIndex].needsOCR else { return nil }
				let doc = Unchecked(value: renderDocument)
				let pageNumber = plans[planIndex].pageNumber
				let pdfDpi = config.pdfDpi
				return Task.detached(priority: .userInitiated) {
					Unchecked(
						value: try renderPDFPage(
							document: doc.value,
							pageIndex: pageNumber,
							colorSpace: CGColorSpaceCreateDeviceRGB(),
							requestedDpi: pdfDpi
						))
				}
			}

			var prefetchIndex = plans.firstIndex { $0.needsOCR }
			var prefetch = prefetchIndex.flatMap { startRender(planIndex: $0) }

			onProgress?(0, pageCount)
			for (index, plan) in plans.enumerated() {
				try checkError()
				let result: RecognizedPage
				let ocrImage: DebugImageSize?
				if plan.needsOCR {
					let raster: CGImage
					if let task = prefetch, prefetchIndex == index {
						raster = try await task.value.value
						prefetchIndex = plans[(index + 1)...].firstIndex { $0.needsOCR }
						prefetch = prefetchIndex.flatMap { startRender(planIndex: $0) }
					} else {
						raster = try renderPDFPage(
							document: document,
							pageIndex: plan.pageNumber,
							colorSpace: fallbackColorSpace,
							requestedDpi: config.pdfDpi
						)
					}
					ocrImage = collectDebug ? DebugImageSize(width: raster.width, height: raster.height) : nil
					result = try await recognize(
						raster,
						options: config.options,
						ocrStrategy: config.ocrStrategy,
						collectDebug: collectDebug,
						onWarning: config.onWarning
					)
				} else {
					ocrImage = nil
					result = skippedPage(strategy: config.ocrStrategy, reason: "existing-text-layer", collectDebug: collectDebug)
				}

				writePage(
					mediaBox: plan.displayBox,
					ocr: result.ocr,
					into: context,
					debugOverlay: debugContext?.writer.options.drawOverlay == true,
					debugObservations: result.debug?.observations ?? []
				) { context in
					context.concatenate(plan.drawingTransform)
					context.drawPDFPage(plan.page)
				}
				try checkError()
				if let debugContext {
					try debugContext.writer.write(
						debugRecord(
							context: debugContext,
							sourcePage: plan.pageNumber,
							sourcePageCount: pageCount,
							outputPage: debugContext.outputPageOffset + index + 1,
							outputPageCount: debugContext.outputPageCount ?? pageCount,
							ocrImage: ocrImage,
							mediaBox: plan.displayBox,
							result: result
						))
				}
				onProgress?(index + 1, pageCount)
			}
			return pageCount

		case .image(let page):
			try checkError()
			onProgress?(0, 1)
			let result = try await recognize(
				page.image,
				options: config.options,
				ocrStrategy: config.ocrStrategy,
				collectDebug: collectDebug,
				onWarning: config.onWarning
			)
			writePage(
				mediaBox: page.mediaBox,
				ocr: result.ocr,
				into: context,
				debugOverlay: debugContext?.writer.options.drawOverlay == true,
				debugObservations: result.debug?.observations ?? []
			) { context in
				context.concatenate(
					page.visiblePDFPage.getDrawingTransform(
						.cropBox, rect: page.mediaBox, rotate: 0, preserveAspectRatio: false
					))
				context.drawPDFPage(page.visiblePDFPage)
			}
			try checkError()
			if let debugContext {
				try debugContext.writer.write(
					debugRecord(
						context: debugContext,
						sourcePage: 1,
						sourcePageCount: 1,
						outputPage: debugContext.outputPageOffset + 1,
						outputPageCount: debugContext.outputPageCount ?? 1,
						ocrImage: DebugImageSize(width: page.image.width, height: page.image.height),
						mediaBox: page.mediaBox,
						result: result
					))
			}
			onProgress?(1, 1)
			return 1
		}
	}

	// MARK: - Page composition

	private static func pageHasTextLayer(_ page: CGPDFPage) -> Bool {
		let contentStream = CGPDFContentStreamCreateWithPage(page)
		defer { CGPDFContentStreamRelease(contentStream) }
		guard let operatorTable = CGPDFOperatorTableCreate() else {
			return false
		}
		defer { CGPDFOperatorTableRelease(operatorTable) }

		let callback: CGPDFOperatorCallback = { _, info in
			info?.assumingMemoryBound(to: Bool.self).pointee = true
		}
		for textOperator in ["Tj", "TJ", "'", "\""] {
			CGPDFOperatorTableSetCallback(operatorTable, textOperator, callback)
		}

		var hasText = false
		withUnsafeMutablePointer(to: &hasText) { pointer in
			let scanner = CGPDFScannerCreate(contentStream, operatorTable, UnsafeMutableRawPointer(pointer))
			CGPDFScannerScan(scanner)
			CGPDFScannerRelease(scanner)
		}
		return hasText
	}

	private static func writePage(
		mediaBox: CGRect,
		ocr: OCRResult,
		into context: CGContext,
		debugOverlay: Bool,
		debugObservations: [DebugOCRObservation],
		drawVisible: (CGContext) -> Void
	) {
		var box = mediaBox
		let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
		let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
		context.beginPDFPage(pageInfo as CFDictionary)

		context.saveGState()
		context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
		context.fill(mediaBox)
		drawVisible(context)
		context.restoreGState()

		context.saveGState()
		context.setTextDrawingMode(.invisible)
		for observation in ocr.observations {
			if observation.words.isEmpty {
				drawInvisibleText(observation.text, normalizedBox: observation.boundingBox, mediaBox: mediaBox, into: context)
			} else {
				drawInvisibleWords(observation.words, lineBox: observation.boundingBox, mediaBox: mediaBox, into: context)
			}
		}
		context.restoreGState()

		if debugOverlay {
			drawDebugOverlay(ocr: ocr, debugObservations: debugObservations, mediaBox: mediaBox, into: context)
		}
		context.endPDFPage()
	}

	static func pdfRect(normalizedBox box: BoundingBox, mediaBox: CGRect) -> CGRect {
		CGRect(
			x: mediaBox.minX + CGFloat(box.x) * mediaBox.width,
			y: mediaBox.minY + CGFloat(1 - box.y - box.height) * mediaBox.height,
			width: CGFloat(box.width) * mediaBox.width,
			height: CGFloat(box.height) * mediaBox.height
		)
	}

	private static func drawInvisibleWords(
		_ words: [WordBox],
		lineBox: BoundingBox,
		mediaBox: CGRect,
		into context: CGContext
	) {
		let obsRect = pdfRect(normalizedBox: lineBox, mediaBox: mediaBox)
		guard obsRect.height > 0 else { return }

		// Use one uniform font size and baseline for all words in an observation
		// so PDF extractors see consistent line geometry while preventing
		// adjacent words from overlapping horizontally.
		let baseFont = makeFont(size: obsRect.height)
		var scale: CGFloat = 1.0
		for (index, word) in words.enumerated() where !word.text.isEmpty {
			let isLast = index + 1 == words.count
			let drawnText = isLast ? word.text : word.text + " "
			let wordWidth = CGFloat(word.boundingBox.width) * mediaBox.width
			let availableWidth: CGFloat
			if !isLast {
				let gapToNext = CGFloat(words[index + 1].boundingBox.x - word.boundingBox.x) * mediaBox.width
				availableWidth = max(gapToNext, wordWidth)
			} else {
				availableWidth = wordWidth
			}
			guard availableWidth > 0 else { continue }
			let lineWidth = CGFloat(CTLineGetTypographicBounds(makeLine(drawnText, font: baseFont), nil, nil, nil))
			if lineWidth > availableWidth {
				scale = min(scale, availableWidth / lineWidth)
			}
		}

		let font = makeFont(size: obsRect.height * scale)
		for (index, word) in words.enumerated() where !word.text.isEmpty {
			let drawnText = index + 1 < words.count ? word.text + " " : word.text
			let line = makeLine(drawnText, font: font)
			var ascent: CGFloat = 0
			var descent: CGFloat = 0
			var leading: CGFloat = 0
			_ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

			let originX = mediaBox.minX + CGFloat(word.boundingBox.x) * mediaBox.width
			context.textMatrix = .identity
			context.textPosition = CGPoint(x: originX, y: obsRect.minY + descent)
			CTLineDraw(line, context)
		}
	}

	private static func drawInvisibleText(
		_ text: String,
		normalizedBox box: BoundingBox,
		mediaBox: CGRect,
		into context: CGContext
	) {
		guard !text.isEmpty else { return }

		let rect = pdfRect(normalizedBox: box, mediaBox: mediaBox)
		guard rect.height > 0 else { return }

		var line = makeLine(text, font: makeFont(size: rect.height))
		var ascent: CGFloat = 0
		var descent: CGFloat = 0
		var leading: CGFloat = 0
		let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

		if rect.width > 0, lineWidth > rect.width {
			line = makeLine(text, font: makeFont(size: rect.height * (rect.width / lineWidth)))
			_ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
		}

		context.textMatrix = .identity
		context.textPosition = CGPoint(x: rect.minX, y: rect.minY + descent)
		CTLineDraw(line, context)
	}

	private static func makeLine(_ text: String, font: CTFont) -> CTLine {
		let attributes: [NSAttributedString.Key: Any] = [
			NSAttributedString.Key(kCTFontAttributeName as String): font
		]
		return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
	}

	private static func makeFont(size: CGFloat) -> CTFont {
		let clamped = max(size, 0.1)
		if let system = CTFontCreateUIFontForLanguage(.system, clamped, nil) {
			return system
		}
		return CTFontCreateWithName("Helvetica" as CFString, clamped, nil)
	}
}
