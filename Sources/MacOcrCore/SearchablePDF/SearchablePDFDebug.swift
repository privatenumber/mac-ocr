import CoreGraphics
import Foundation

extension SearchablePDF {
	struct DebugContext {
		let writer: DebugWriter
		let source: ImageSource
		let sourceIndex: Int
		let outputPageOffset: Int
		let outputPageCount: Int?
		let config: RenderConfig
	}

	final class DebugWriter {
		let options: DebugOptions
		private let handle: FileHandle

		init(options: DebugOptions) throws {
			self.options = options
			try FileManager.default.createDirectory(
				at: options.jsonlURL.deletingLastPathComponent(),
				withIntermediateDirectories: true
			)
			FileManager.default.createFile(atPath: options.jsonlURL.path, contents: nil)
			handle = try FileHandle(forWritingTo: options.jsonlURL)
			try handle.truncate(atOffset: 0)
		}

		func write(_ record: DebugPageRecord) throws {
			let line = try encodeJSONLine(record) + "\n"
			if #available(macOS 10.15.4, *) {
				try handle.write(contentsOf: Data(line.utf8))
			} else {
				handle.write(Data(line.utf8))
			}
		}

		func close() throws {
			if #available(macOS 10.15.4, *) {
				try handle.close()
			} else {
				handle.closeFile()
			}
		}
	}

	struct DebugPageRecord: Encodable {
		let schema = "mac-ocr.searchable-pdf.debug"
		let schemaVersion = 2
		let source: DebugSource
		let output: DebugOutput
		let geometry: DebugGeometry
		let recognition: DebugRecognition
		let ocr: DebugOCR
	}

	struct DebugRecognizedPage {
		let recognition: DebugRecognition
		let observations: [DebugOCRObservation]
	}

	struct DebugSource: Encodable {
		let input: ImageSource
		let index: Int
		let page: Int
		let pageCount: Int
	}

	struct DebugOutput: Encodable {
		let page: Int
		let pageCount: Int
	}

	struct DebugGeometry: Encodable {
		let ocrImage: DebugImageSize?
		let pdfPage: DebugPDFPage
		let render: DebugRender
		let coordinates = DebugCoordinates()
	}

	struct DebugRender: Encodable {
		let effectiveImageDpi: DebugDPI?
		let requestedPdfDpi: Int?
		let imagePageDpi: Double?
		let imageDownsampleDpi: Double?
		let imageQuality: Double?
	}

	struct DebugDPI: Encodable {
		let width: Double
		let height: Double
	}

	struct DebugCoordinates: Encodable {
		let boundingBox = DebugCoordinateSpace(
			units: "normalized",
			origin: "top-left",
			relativeTo: "ocrImage"
		)
		let pdfBox = DebugCoordinateSpace(
			units: "points",
			origin: "bottom-left",
			relativeTo: "pdfPage"
		)
	}

	struct DebugCoordinateSpace: Encodable {
		let units: String
		let origin: String
		let relativeTo: String
	}

	struct DebugRecognition: Encodable {
		let strategy: String
		let effectiveStrategy: String
		let skipped: Bool
		let skipReason: String?
		let passes: DebugPasses
	}

	struct DebugPasses: Encodable {
		let full: DebugFullPass?
		let partitioned: DebugPartitionedPass?
	}

	struct DebugFullPass: Encodable {
		let type = "full-page"
		let enabled: Bool
		let observationCount: Int
	}

	struct DebugPartitionedPass: Encodable {
		let type = "partitioned"
		let enabled: Bool
		let reason: String
		let algorithm: String?
		let partitionCount: Int?
		let metrics: DebugOCRMetrics
		let thresholds: DebugPartitionThresholds
		let partitions: [DebugPartitionSummary]?
	}

	struct DebugOCRMetrics: Encodable {
		let megapixels: Double?
		let maxDimension: Int?
		let medianTextHeight: Double?
		let p25TextHeight: Double?

		init(_ metrics: OCRMetrics) {
			megapixels = metrics.megapixels
			maxDimension = metrics.maxDimension
			medianTextHeight = metrics.medianTextHeight
			p25TextHeight = metrics.p25TextHeight
		}
	}

	struct DebugPartitionThresholds: Encodable {
		let minMegapixels = SearchablePDF.autoMinMegapixels
		let minMaxDimension = SearchablePDF.autoMinMaxDimension
		let medianTextHeight = SearchablePDF.smallTextMedianThreshold
		let p25TextHeight = SearchablePDF.smallTextP25Threshold
		let minPartitionMegapixels = SearchablePDF.minPartitionMegapixels
		let minPartitionMaxDimension = SearchablePDF.minPartitionMaxDimension
		let minPartitionTextLength = SearchablePDF.minPartitionTextLength
		let minPartitionConfidence = SearchablePDF.minPartitionConfidence
	}

	struct DebugPartitionSummary: Encodable {
		let id: String
		let depth: Int
		let box: BoundingBox
		let raw: Int
		let accepted: Int
		let rejected: Int
	}

	struct DebugImageSize: Encodable {
		let width: Int
		let height: Int
	}

	struct DebugPDFPage: Encodable {
		let mediaBox: DebugRect
		let rotation: Int
	}

	struct DebugRect: Encodable {
		let x: Double
		let y: Double
		let width: Double
		let height: Double

		init(_ rect: CGRect) {
			x = Double(rect.origin.x)
			y = Double(rect.origin.y)
			width = Double(rect.width)
			height = Double(rect.height)
		}
	}

	struct DebugOCR: Encodable {
		let text: String
		let observations: [DebugObservationRecord]

		init(ocr: OCRResult, observations: [DebugOCRObservation], mediaBox: CGRect) {
			text = ocr.text
			self.observations = observations.map { observation in
				DebugObservationRecord(observation: observation, mediaBox: mediaBox)
			}
		}
	}

	struct DebugObservationRecord: Encodable {
		let id: Int
		let status: String
		let text: String
		let confidence: Float
		let requestRevision: Int
		let boundingBox: BoundingBox
		let pdfBox: DebugRect?
		let origin: DebugObservationOrigin
		let rejection: DebugRejection?
		let candidates: [TextCandidate]?
		let words: [DebugWord]?

		init(observation: DebugOCRObservation, mediaBox: CGRect) {
			id = observation.id
			status = observation.status.rawValue
			text = observation.observation.text
			confidence = observation.observation.confidence
			requestRevision = observation.observation.requestRevision
			boundingBox = observation.observation.boundingBox
			if observation.status.isAccepted {
				pdfBox = DebugRect(SearchablePDF.pdfRect(normalizedBox: observation.observation.boundingBox, mediaBox: mediaBox))
			} else {
				pdfBox = nil
			}
			origin = DebugObservationOrigin(observation: observation)
			rejection = observation.status.rejection
			candidates = observation.observation.candidates.isEmpty ? nil : observation.observation.candidates
			words = observation.observation.words.isEmpty ? nil : observation.observation.words.map(DebugWord.init(word:))
		}
	}

	struct DebugObservationOrigin: Encodable {
		let passId: String
		let partitionId: String?
		let depth: Int?
		let edgeTouching: Bool?

		init(observation: DebugOCRObservation) {
			let source = observation.observation.source
			passId = source?.pass ?? "full"
			partitionId = observation.partitionId
			depth = source?.depth
			edgeTouching = passId == "partition" ? source?.edgeTouching ?? false : nil
		}
	}

	struct DebugOCRObservation {
		let id: Int
		let partitionId: String?
		let observation: Observation
		var status: DebugObservationStatus
	}

	enum DebugObservationStatus {
		case accepted
		case rejected(DebugRejection)

		var rawValue: String {
			switch self {
			case .accepted: return "accepted"
			case .rejected: return "rejected"
			}
		}

		var isAccepted: Bool {
			if case .accepted = self { return true }
			return false
		}

		var rejection: DebugRejection? {
			if case .rejected(let rejection) = self { return rejection }
			return nil
		}
	}

	struct DebugRejection: Encodable {
		let reason: String
		let supersededBy: Int?
		let detail: DebugRejectionDetail?
	}

	struct DebugRejectionDetail: Encodable {
		let iou: Double?
		let intersectionOverSmallerArea: Double?
		let rejectedScore: Double?
		let keptScore: Double?
		let textLength: Int?
		let minimumTextLength: Int?
		let textHeight: Double?
		let minimumTextHeight: Float?
		let confidence: Float?
		let minimumConfidence: Float?

		init(
			iou: Double? = nil,
			intersectionOverSmallerArea: Double? = nil,
			rejectedScore: Double? = nil,
			keptScore: Double? = nil,
			textLength: Int? = nil,
			minimumTextLength: Int? = nil,
			textHeight: Double? = nil,
			minimumTextHeight: Float? = nil,
			confidence: Float? = nil,
			minimumConfidence: Float? = nil
		) {
			self.iou = iou
			self.intersectionOverSmallerArea = intersectionOverSmallerArea
			self.rejectedScore = rejectedScore
			self.keptScore = keptScore
			self.textLength = textLength
			self.minimumTextLength = minimumTextLength
			self.textHeight = textHeight
			self.minimumTextHeight = minimumTextHeight
			self.confidence = confidence
			self.minimumConfidence = minimumConfidence
		}
	}

	struct DebugMergeRejection {
		let observation: DebugOCRObservation
		let rejection: DebugRejection
	}

	struct DebugPartitionStats {
		let id: String
		let depth: Int
		let box: BoundingBox
		let raw: Int
	}

	struct DebugWord: Encodable {
		let text: String
		let boundingBox: BoundingBox

		init(word: WordBox) {
			text = word.text
			boundingBox = word.boundingBox
		}
	}

	static func writeSkippedPDFDebugRecords(
		document: CGPDFDocument,
		source: ImageSource,
		sourceIndex: Int,
		outputPageOffset: Int,
		outputPageCount: Int,
		config: RenderConfig,
		writer: DebugWriter
	) throws {
		let sourcePageCount = document.numberOfPages
		let skipped = skippedPage(strategy: config.ocrStrategy, reason: "existing-text-layer", collectDebug: true)
		let context = DebugContext(
			writer: writer,
			source: source,
			sourceIndex: sourceIndex,
			outputPageOffset: outputPageOffset,
			outputPageCount: outputPageCount,
			config: config
		)
		for pageNumber in 1...sourcePageCount {
			guard let page = document.page(at: pageNumber) else {
				throw MessageError("Could not load PDF page \(pageNumber)")
			}
			let mediaBox = page.getBoxRect(.mediaBox)
			try writer.write(
				debugRecord(
					context: context,
					sourcePage: pageNumber,
					sourcePageCount: sourcePageCount,
					outputPage: outputPageOffset + pageNumber,
					outputPageCount: outputPageCount,
					ocrImage: nil,
					mediaBox: mediaBox,
					pdfRotation: Int(page.rotationAngle),
					result: skipped
				))
		}
	}

	static func debugRecord(
		context: DebugContext,
		sourcePage: Int,
		sourcePageCount: Int,
		outputPage: Int,
		outputPageCount: Int,
		ocrImage: DebugImageSize?,
		mediaBox: CGRect,
		pdfRotation: Int = 0,
		result: RecognizedPage
	) -> DebugPageRecord {
		let debug =
			result.debug
			?? DebugRecognizedPage(
				recognition: DebugRecognition(
					strategy: context.config.ocrStrategy.rawValue,
					effectiveStrategy: "standard",
					skipped: false,
					skipReason: nil,
					passes: DebugPasses(full: nil, partitioned: nil)
				),
				observations: []
			)
		return DebugPageRecord(
			source: DebugSource(
				input: context.source,
				index: context.sourceIndex,
				page: sourcePage,
				pageCount: sourcePageCount
			),
			output: DebugOutput(page: outputPage, pageCount: outputPageCount),
			geometry: DebugGeometry(
				ocrImage: ocrImage,
				pdfPage: DebugPDFPage(mediaBox: DebugRect(mediaBox), rotation: pdfRotation),
				render: debugRender(ocrImage: ocrImage, mediaBox: mediaBox, config: context.config)
			),
			recognition: debug.recognition,
			ocr: DebugOCR(ocr: result.ocr, observations: debug.observations, mediaBox: mediaBox)
		)
	}

	static func debugRender(ocrImage: DebugImageSize?, mediaBox: CGRect, config: RenderConfig) -> DebugRender {
		let dpi: DebugDPI?
		if let ocrImage, mediaBox.width > 0, mediaBox.height > 0 {
			dpi = DebugDPI(
				width: Double(ocrImage.width) / Double(mediaBox.width) * 72,
				height: Double(ocrImage.height) / Double(mediaBox.height) * 72
			)
		} else {
			dpi = nil
		}
		return DebugRender(
			effectiveImageDpi: dpi,
			requestedPdfDpi: config.pdfDpi,
			imagePageDpi: config.imagePageDpi,
			imageDownsampleDpi: config.imageDownsampleDpi,
			imageQuality: config.imageQuality
		)
	}

	static func debugRecognition(
		strategy: OCRStrategy,
		effectiveStrategy: String,
		decision: PartitionDecision,
		fullObservationCount: Int,
		partitions: [DebugPartitionSummary]?
	) -> DebugRecognition {
		DebugRecognition(
			strategy: strategy.rawValue,
			effectiveStrategy: effectiveStrategy,
			skipped: false,
			skipReason: nil,
			passes: DebugPasses(
				full: DebugFullPass(enabled: true, observationCount: fullObservationCount),
				partitioned: DebugPartitionedPass(
					enabled: decision.enabled,
					reason: decision.reason,
					algorithm: decision.enabled ? "recursive-bisection" : nil,
					partitionCount: decision.enabled ? partitions?.count ?? 0 : nil,
					metrics: DebugOCRMetrics(decision.metrics),
					thresholds: DebugPartitionThresholds(),
					partitions: partitions?.isEmpty == false ? partitions : nil
				)
			)
		)
	}

	static func partitionSummaries(
		from stats: [DebugPartitionStats],
		observations: [DebugOCRObservation]
	) -> [DebugPartitionSummary] {
		stats.map { stat in
			var accepted = 0
			var rejected = 0
			for observation in observations where observation.partitionId == stat.id {
				if observation.status.isAccepted {
					accepted += 1
				} else {
					rejected += 1
				}
			}
			return DebugPartitionSummary(
				id: stat.id,
				depth: stat.depth,
				box: stat.box,
				raw: stat.raw,
				accepted: accepted,
				rejected: rejected
			)
		}
	}

	static func rejectObservation(
		id: Int,
		rejection: DebugRejection,
		in observations: inout [DebugOCRObservation]
	) {
		for index in observations.indices where observations[index].id == id {
			observations[index].status = .rejected(rejection)
			return
		}
	}

	static func drawDebugOverlay(
		ocr: OCRResult,
		debugObservations: [DebugOCRObservation],
		mediaBox: CGRect,
		into context: CGContext
	) {
		context.saveGState()
		context.setLineWidth(max(min(mediaBox.width, mediaBox.height) * 0.001, 0.5))
		context.setStrokeColor(red: 1, green: 0, blue: 0, alpha: 0.85)
		for observation in ocr.observations {
			context.stroke(pdfRect(normalizedBox: observation.boundingBox, mediaBox: mediaBox))
		}
		context.setStrokeColor(red: 0, green: 0.25, blue: 1, alpha: 0.85)
		for observation in ocr.observations {
			for word in observation.words {
				context.stroke(pdfRect(normalizedBox: word.boundingBox, mediaBox: mediaBox))
			}
		}
		context.setStrokeColor(red: 1, green: 0.55, blue: 0, alpha: 0.85)
		for observation in debugObservations where !observation.status.isAccepted {
			context.stroke(pdfRect(normalizedBox: observation.observation.boundingBox, mediaBox: mediaBox))
		}
		context.restoreGState()
	}
}
