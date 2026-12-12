import CoreGraphics
import Foundation

extension SearchablePDF {
	struct RecognizedPage {
		let ocr: OCRResult
		let debug: DebugRecognizedPage?
	}

	struct PartitionDecision {
		let enabled: Bool
		let strategy: OCRStrategy
		let reason: String
		let metrics: OCRMetrics
	}

	struct Partition {
		let box: BoundingBox
		let depth: Int
	}

	struct OCRMetrics {
		let megapixels: Double
		let maxDimension: Int
		let medianTextHeight: Double?
		let p25TextHeight: Double?
	}

	// Vision does not publish its text recognizer's internal working resolution.
	// A representative lease scan preserved useful recall once child regions
	// landed in the low-single-digit megapixel range; split parents only while
	// they are large enough for their children to stay near that range.
	static let minPartitionMegapixels = 8.0
	static let minPartitionMaxDimension = 2800
	static let autoMinMegapixels = 8.0
	static let autoMinMaxDimension = 2500
	static let smallTextP25Threshold = 0.015
	static let smallTextMedianThreshold = 0.02
	static let minPartitionTextLength = 2
	static let minPartitionConfidence: Float = 0.3
	static let partitionWarningEstimatedPasses = 32

	static func skippedPage(strategy: OCRStrategy, reason: String, collectDebug: Bool) -> RecognizedPage {
		let debug: DebugRecognizedPage?
		if collectDebug {
			let recognition = DebugRecognition(
				strategy: strategy.rawValue,
				effectiveStrategy: "skipped",
				skipped: true,
				skipReason: reason,
				passes: DebugPasses(full: nil, partitioned: nil)
			)
			debug = DebugRecognizedPage(recognition: recognition, observations: [])
		} else {
			debug = nil
		}
		return RecognizedPage(ocr: OCRResult(text: "", observations: []), debug: debug)
	}

	static func recognize(
		_ image: CGImage,
		options: OCROptions,
		ocrStrategy: OCRStrategy,
		collectDebug: Bool,
		onWarning: ((Warning) -> Void)? = nil
	) async throws -> RecognizedPage {
		// The invisible layer is positioned per word, so opt in to the
		// word-geometry computation the plain `ocr` path skips.
		var wordOptions = options
		wordOptions.includeWordGeometry = true

		let full = try await recognize(image, options: wordOptions, source: ObservationSource(pass: "full"))
		let decision = partitionDecision(strategy: ocrStrategy, image: image, fullResult: full, options: wordOptions)

		guard decision.enabled else {
			let debug: DebugRecognizedPage?
			if collectDebug {
				let fullDebug = full.observations.enumerated().map { index, observation in
					DebugOCRObservation(id: index + 1, partitionId: nil, observation: observation, status: .accepted)
				}
				let recognition = debugRecognition(
					strategy: ocrStrategy,
					effectiveStrategy: "standard",
					decision: decision,
					fullObservationCount: full.observations.count,
					partitions: nil
				)
				debug = DebugRecognizedPage(recognition: recognition, observations: fullDebug)
			} else {
				debug = nil
			}
			return RecognizedPage(ocr: full, debug: debug)
		}

		if estimatedPartitionPasses(image: image, limit: partitionWarningEstimatedPasses) >= partitionWarningEstimatedPasses {
			onWarning?(partitionWarning(image: image))
		}
		return try await recognizePartitioned(
			image,
			options: wordOptions,
			fullResult: full,
			decision: decision,
			collectDebug: collectDebug
		)
	}

	private static func recognize(_ image: CGImage, options: OCROptions, source: ObservationSource) async throws -> OCRResult {
		let session = VisionSession(image: image, orientation: .up)
		let result = try await VisionRuntime.shared.run(session) { session in
			try recognizeText(in: session, options: options)
		}
		return withSource(source, result: result)
	}

	private static func recognizePartitioned(
		_ image: CGImage,
		options: OCROptions,
		fullResult: OCRResult,
		decision: PartitionDecision,
		collectDebug: Bool
	) async throws -> RecognizedPage {
		var accepted = fullResult.observations.enumerated().map { index, observation in
			DebugOCRObservation(id: index + 1, partitionId: nil, observation: observation, status: .accepted)
		}
		var debugObservations = collectDebug ? accepted : []
		var queue = split(Partition(box: BoundingBox(x: 0, y: 0, width: 1, height: 1), depth: 0), image: image)
		var partitionCount = 0
		var partitionStats: [DebugPartitionStats] = []
		var nextObservationId = accepted.count + 1

		while !queue.isEmpty {
			let partition = queue.removeFirst()
			guard let partitionImage = crop(image, to: partition.box) else { continue }
			partitionCount += 1
			let partitionId = "p\(partitionCount)"
			let localResult = try await recognize(
				partitionImage,
				options: options,
				source: ObservationSource(pass: "partition", partition: partition.box, edgeTouching: false, depth: partition.depth)
			)
			if collectDebug {
				partitionStats.append(
					DebugPartitionStats(
						id: partitionId,
						depth: partition.depth,
						box: partition.box,
						raw: localResult.observations.count
					)
				)
			}
			for observation in localResult.observations {
				let remapped = remap(observation, from: partition)
				var candidate = DebugOCRObservation(
					id: nextObservationId,
					partitionId: collectDebug ? partitionId : nil,
					observation: remapped,
					status: .accepted
				)
				nextObservationId += 1
				if let rejection = partitionRejection(for: remapped, options: options) {
					if collectDebug {
						candidate.status = .rejected(rejection)
						debugObservations.append(candidate)
					}
					continue
				}
				if let rejected = merge(candidate, into: &accepted), collectDebug {
					if rejected.observation.id == candidate.id {
						candidate.status = .rejected(rejected.rejection)
						debugObservations.append(candidate)
					} else {
						rejectObservation(id: rejected.observation.id, rejection: rejected.rejection, in: &debugObservations)
						debugObservations.append(candidate)
					}
				} else if collectDebug {
					debugObservations.append(candidate)
				}
			}

			if shouldSplitPartition(localResult, image: partitionImage) {
				queue.append(contentsOf: split(partition, image: image))
			}
		}

		let sorted = readingOrder(accepted.map(\.observation))
		let debug: DebugRecognizedPage?
		if collectDebug {
			let recognition = debugRecognition(
				strategy: decision.strategy,
				effectiveStrategy: "partitioned",
				decision: decision,
				fullObservationCount: fullResult.observations.count,
				partitions: partitionSummaries(from: partitionStats, observations: debugObservations)
			)
			debug = DebugRecognizedPage(recognition: recognition, observations: debugObservations)
		} else {
			debug = nil
		}
		return RecognizedPage(
			ocr: OCRResult(text: sorted.map(\.text).joined(separator: "\n"), observations: sorted),
			debug: debug
		)
	}

	static func readingOrder(_ observations: [Observation]) -> [Observation] {
		var ordered = observations.sorted {
			$0.boundingBox.y + $0.boundingBox.height < $1.boundingBox.y + $1.boundingBox.height
		}
		var end = ordered.count
		while end > 0 {
			// All boxes in a row must share a horizontal line. Pairwise overlap
			// is not transitive, so it cannot be part of a sort predicate.
			var start = end - 1
			var top = ordered[start].boundingBox.y
			while start > 0 {
				let box = ordered[start - 1].boundingBox
				guard box.y + box.height > top else { break }
				top = max(top, box.y)
				start -= 1
			}
			ordered[start..<end].sort { $0.boundingBox.x < $1.boundingBox.x }
			end = start
		}
		return ordered
	}

	private static func crop(_ image: CGImage, to partition: BoundingBox) -> CGImage? {
		let rect = CGRect(
			x: CGFloat(partition.x) * CGFloat(image.width),
			y: CGFloat(partition.y) * CGFloat(image.height),
			width: CGFloat(partition.width) * CGFloat(image.width),
			height: CGFloat(partition.height) * CGFloat(image.height)
		).integral
		return image.cropping(to: rect)
	}

	private static func partitionDecision(
		strategy: OCRStrategy,
		image: CGImage,
		fullResult: OCRResult,
		options: OCROptions
	) -> PartitionDecision {
		let metrics = ocrMetrics(image: image, result: fullResult)
		if options.regionOfInterest != nil {
			return PartitionDecision(enabled: false, strategy: strategy, reason: "roi-set", metrics: metrics)
		}
		switch strategy {
		case .standard:
			return PartitionDecision(enabled: false, strategy: strategy, reason: "standard", metrics: metrics)
		case .partitioned:
			return PartitionDecision(enabled: true, strategy: strategy, reason: "forced", metrics: metrics)
		case .auto:
			guard metrics.megapixels >= autoMinMegapixels || metrics.maxDimension >= autoMinMaxDimension else {
				return PartitionDecision(enabled: false, strategy: strategy, reason: "image-small", metrics: metrics)
			}
			guard !fullResult.observations.isEmpty else {
				return PartitionDecision(enabled: true, strategy: strategy, reason: "large-image-no-text", metrics: metrics)
			}
			if (metrics.p25TextHeight ?? 1) < smallTextP25Threshold {
				return PartitionDecision(enabled: true, strategy: strategy, reason: "large-image-small-p25-text", metrics: metrics)
			}
			if (metrics.medianTextHeight ?? 1) < smallTextMedianThreshold {
				return PartitionDecision(enabled: true, strategy: strategy, reason: "large-image-small-median-text", metrics: metrics)
			}
			return PartitionDecision(enabled: false, strategy: strategy, reason: "text-large-enough", metrics: metrics)
		}
	}

	private static func partitionWarning(image: CGImage) -> Warning {
		let megapixels = Double(image.width * image.height) / 1_000_000
		return Warning(
			message: String(
				format: "very large image (%dx%d, %.1f MP); partitioned OCR may take a while",
				image.width,
				image.height,
				megapixels
			)
		)
	}

	private static func estimatedPartitionPasses(image: CGImage, limit: Int) -> Int {
		var queue = split(Partition(box: BoundingBox(x: 0, y: 0, width: 1, height: 1), depth: 0), image: image)
		var passes = 0
		while !queue.isEmpty, passes < limit {
			let partition = queue.removeFirst()
			passes += 1
			let width = Int((Double(image.width) * partition.box.width).rounded())
			let height = Int((Double(image.height) * partition.box.height).rounded())
			guard shouldSplitPartitionImage(width: width, height: height) else { continue }
			queue.append(contentsOf: split(partition, image: image))
		}
		return passes
	}

	private static func ocrMetrics(image: CGImage, result: OCRResult) -> OCRMetrics {
		let heights = result.observations.map(\.boundingBox.height).sorted()
		return OCRMetrics(
			megapixels: Double(image.width * image.height) / 1_000_000,
			maxDimension: max(image.width, image.height),
			medianTextHeight: percentile(0.5, values: heights),
			p25TextHeight: percentile(0.25, values: heights)
		)
	}

	private static func shouldSplitPartitionImage(width: Int, height: Int) -> Bool {
		let megapixels = Double(width * height) / 1_000_000
		let maxDimension = max(width, height)
		return megapixels >= minPartitionMegapixels || maxDimension >= minPartitionMaxDimension
	}

	private static func percentile(_ percentile: Double, values: [Double]) -> Double? {
		guard !values.isEmpty else { return nil }
		let index = Int((Double(values.count - 1) * percentile).rounded(.down))
		return values[min(max(index, 0), values.count - 1)]
	}

	private static func split(_ partition: Partition, image: CGImage) -> [Partition] {
		let partitionWidth = partition.box.width * Double(image.width)
		let partitionHeight = partition.box.height * Double(image.height)
		let depth = partition.depth + 1
		if partitionWidth >= partitionHeight {
			return [
				Partition(
					box: BoundingBox(x: partition.box.x, y: partition.box.y, width: partition.box.width * 0.55, height: partition.box.height),
					depth: depth
				),
				Partition(
					box: BoundingBox(
						x: partition.box.x + partition.box.width * 0.45,
						y: partition.box.y,
						width: partition.box.width * 0.55,
						height: partition.box.height
					),
					depth: depth
				),
			]
		}
		return [
			Partition(
				box: BoundingBox(x: partition.box.x, y: partition.box.y, width: partition.box.width, height: partition.box.height * 0.55),
				depth: depth
			),
			Partition(
				box: BoundingBox(
					x: partition.box.x,
					y: partition.box.y + partition.box.height * 0.45,
					width: partition.box.width,
					height: partition.box.height * 0.55
				),
				depth: depth
			),
		]
	}

	private static func shouldSplitPartition(_ result: OCRResult, image: CGImage) -> Bool {
		guard shouldSplitPartitionImage(width: image.width, height: image.height) else { return false }
		guard !result.observations.isEmpty else { return true }
		let heights = result.observations.map(\.boundingBox.height).sorted()
		if let p25 = percentile(0.25, values: heights), p25 < smallTextP25Threshold { return true }
		if let median = percentile(0.5, values: heights), median < smallTextMedianThreshold { return true }
		return false
	}

	private static func withSource(_ source: ObservationSource, result: OCRResult) -> OCRResult {
		let observations = result.observations.map { observation in
			Observation(
				text: observation.text,
				confidence: observation.confidence,
				requestRevision: observation.requestRevision,
				boundingBox: observation.boundingBox,
				candidates: observation.candidates,
				words: observation.words,
				source: source
			)
		}
		return OCRResult(text: observations.map(\.text).joined(separator: "\n"), observations: observations)
	}

	private static func remap(_ observation: Observation, from partition: Partition) -> Observation {
		let box = remap(observation.boundingBox, from: partition.box)
		let words = observation.words.map { word in
			WordBox(text: word.text, boundingBox: remap(word.boundingBox, from: partition.box))
		}
		let edgeTouching = touchesInternalEdge(observation.boundingBox, partition: partition.box)
		return Observation(
			text: observation.text,
			confidence: observation.confidence,
			requestRevision: observation.requestRevision,
			boundingBox: box,
			candidates: observation.candidates,
			words: words,
			source: ObservationSource(pass: "partition", partition: partition.box, edgeTouching: edgeTouching, depth: partition.depth)
		)
	}

	private static func remap(_ box: BoundingBox, from tile: BoundingBox) -> BoundingBox {
		BoundingBox(
			x: tile.x + box.x * tile.width,
			y: tile.y + box.y * tile.height,
			width: box.width * tile.width,
			height: box.height * tile.height
		)
	}

	private static func touchesInternalEdge(_ box: BoundingBox, partition: BoundingBox) -> Bool {
		let threshold = 0.02
		let pageThreshold = 0.0001
		let touchesLeft = box.x <= threshold && partition.x > pageThreshold
		let touchesTop = box.y <= threshold && partition.y > pageThreshold
		let touchesRight = box.x + box.width >= 1 - threshold && partition.x + partition.width < 1 - pageThreshold
		let touchesBottom = box.y + box.height >= 1 - threshold && partition.y + partition.height < 1 - pageThreshold
		return touchesLeft || touchesTop || touchesRight || touchesBottom
	}

	private static func merge(
		_ observation: DebugOCRObservation,
		into observations: inout [DebugOCRObservation]
	) -> DebugMergeRejection? {
		guard let index = observations.firstIndex(where: { isDuplicate($0.observation, observation.observation) }) else {
			observations.append(observation)
			return nil
		}
		let existing = observations[index]
		let existingText = existing.observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
		let newText = observation.observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
		if existingText.contains(newText), existingText.count > newText.count {
			return DebugMergeRejection(
				observation: observation,
				rejection: dedupeRejection(reason: "contained", rejected: observation, kept: existing)
			)
		}
		if newText.contains(existingText), newText.count > existingText.count {
			observations[index] = observation
			return DebugMergeRejection(
				observation: existing,
				rejection: dedupeRejection(reason: "contained", rejected: existing, kept: observation)
			)
		}
		if score(observation.observation) > score(existing.observation) {
			observations[index] = observation
			return DebugMergeRejection(
				observation: existing,
				rejection: dedupeRejection(reason: "duplicate", rejected: existing, kept: observation)
			)
		}
		return DebugMergeRejection(
			observation: observation,
			rejection: dedupeRejection(reason: "duplicate", rejected: observation, kept: existing)
		)
	}

	private static func partitionRejection(for observation: Observation, options: OCROptions) -> DebugRejection? {
		guard observation.source?.pass == "partition" else { return nil }
		let text = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard text.count >= minPartitionTextLength else {
			return DebugRejection(
				reason: "too-short",
				supersededBy: nil,
				detail: DebugRejectionDetail(textLength: text.count, minimumTextLength: minPartitionTextLength)
			)
		}
		guard observation.source?.edgeTouching != true else {
			return DebugRejection(reason: "internal-edge", supersededBy: nil, detail: nil)
		}
		if let minimumTextHeight = options.minimumTextHeight,
			observation.boundingBox.height < Double(minimumTextHeight)
		{
			return DebugRejection(
				reason: "below-min-text-height",
				supersededBy: nil,
				detail: DebugRejectionDetail(textHeight: observation.boundingBox.height, minimumTextHeight: minimumTextHeight)
			)
		}
		guard observation.confidence >= minPartitionConfidence else {
			return DebugRejection(
				reason: "low-confidence",
				supersededBy: nil,
				detail: DebugRejectionDetail(confidence: observation.confidence, minimumConfidence: minPartitionConfidence)
			)
		}
		return nil
	}

	private static func dedupeRejection(
		reason: String,
		rejected: DebugOCRObservation,
		kept: DebugOCRObservation
	) -> DebugRejection {
		DebugRejection(
			reason: reason,
			supersededBy: kept.id,
			detail: DebugRejectionDetail(
				iou: intersectionOverUnion(rejected.observation.boundingBox, kept.observation.boundingBox),
				intersectionOverSmallerArea: intersectionOverSmallerArea(
					rejected.observation.boundingBox,
					kept.observation.boundingBox
				),
				rejectedScore: score(rejected.observation),
				keptScore: score(kept.observation)
			)
		)
	}

	private static func isDuplicate(_ lhs: Observation, _ rhs: Observation) -> Bool {
		guard
			intersectionOverUnion(lhs.boundingBox, rhs.boundingBox) >= 0.5
				|| intersectionOverSmallerArea(lhs.boundingBox, rhs.boundingBox) >= 0.6
		else { return false }
		let lhsText = lhs.text.trimmingCharacters(in: .whitespacesAndNewlines)
		let rhsText = rhs.text.trimmingCharacters(in: .whitespacesAndNewlines)
		return lhsText == rhsText || lhsText.contains(rhsText) || rhsText.contains(lhsText)
	}

	private static func score(_ observation: Observation) -> Double {
		var score = Double(observation.confidence)
		if observation.source?.pass == "full" { score += 0.05 }
		if observation.source?.edgeTouching == true { score -= 0.15 } else { score += 0.05 }
		return score
	}

	private static func intersectionOverUnion(_ lhs: BoundingBox, _ rhs: BoundingBox) -> Double {
		let intersection = intersectionArea(lhs, rhs)
		guard intersection > 0 else { return 0 }
		let union = lhs.width * lhs.height + rhs.width * rhs.height - intersection
		return union > 0 ? intersection / union : 0
	}

	private static func intersectionOverSmallerArea(_ lhs: BoundingBox, _ rhs: BoundingBox) -> Double {
		let intersection = intersectionArea(lhs, rhs)
		guard intersection > 0 else { return 0 }
		let smallerArea = min(lhs.width * lhs.height, rhs.width * rhs.height)
		return smallerArea > 0 ? intersection / smallerArea : 0
	}

	private static func intersectionArea(_ lhs: BoundingBox, _ rhs: BoundingBox) -> Double {
		let intersectionWidth = max(0, min(lhs.x + lhs.width, rhs.x + rhs.width) - max(lhs.x, rhs.x))
		let intersectionHeight = max(0, min(lhs.y + lhs.height, rhs.y + rhs.height) - max(lhs.y, rhs.y))
		return intersectionWidth * intersectionHeight
	}
}
