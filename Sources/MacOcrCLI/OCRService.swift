import ArgumentParser
import Darwin
import Foundation
import MacOcrCore

private struct ServiceRequest: Decodable {
	let arguments: [String]
	let input: Data?
	let path: String?
	let page: Int?
	let regions: Bool?
	let detectOrientation: Bool?
	let includeWordBounds: Bool?
	let password: String?
}

private struct ServiceError: Encodable {
	let kind: String
	let code: String?
	let message: String
	let exitCode: Int32?
	let stderr: String
}

private struct Region: Encodable {
	struct Word: Encodable {
		let text: String
		let bounds: BoundingBox
	}
	let text: String
	let confidence: Float
	let bounds: BoundingBox
	let alternatives: [TextCandidate]?
	let words: [Word]?
}

private struct ServiceResult: Encodable {
	let page: Int
	let pageCount: Int
	let width: Int
	let height: Int
	let text: String
	let regions: [Region]?
}

private struct ServiceResponse: Encodable {
	let result: ServiceResult?
	let error: ServiceError?
}

private func serveDocument(_ request: ServiceRequest, encoder: JSONEncoder) async throws {
	let command = try OCRCommand.parse(request.arguments + ["-"])
	if request.detectOrientation == true {
		guard let input = request.input else { throw ValidationError("Expected image bytes") }
		let correction = try await detectOrientation(input, languages: command.recognition.language)
		try writeResponse(["result": correction], encoder: encoder)
		return
	}
	var options = try command.recognition.buildOCROptions(
		regionOfInterest: try command.common.roi.map(parseRegionOfInterest),
		maxCandidates: command.maxCandidates
	)
	options.includeWordGeometry = request.includeWordBounds == true
	let dpi = resolvedPdfDpi(command.common.pdfDpi)
	let loader: ImageLoader
	if let path = request.path {
		loader = try await openSource(.file(path), pdfDpi: dpi, pdfPassword: request.password)
	} else if let input = request.input {
		loader = try openData(input, pdfDpi: dpi, pdfPassword: request.password)
	} else {
		throw ValidationError("Expected a path or image/PDF bytes")
	}
	let first = request.page ?? 1
	guard first > 0, first <= loader.count else {
		throw ValidationError("Page \(first) outside document with \(loader.count) pages")
	}
	for page in first...(request.page ?? loader.count) {
		if page != first {
			guard let line = readLine() else { return }
			guard line == "next" else { throw ValidationError("Expected next page request") }
		}
		let loaded = try loader.load(page - 1)
		let session = VisionSession(image: loaded.image, orientation: loaded.orientation)
		let result: OCRResult
		if command.common.format == .markdown {
			result = try await DocumentMarkdownEngine.run(session: session, options: options)
		} else {
			result = try await OCREngine.run(session: session, options: options)
		}
		let regions: [Region]? =
			request.regions == true
			? result.observations.map { observation in
				Region(
					text: observation.text,
					confidence: observation.confidence,
					bounds: observation.boundingBox,
					alternatives: command.maxCandidates > 1 ? Array(observation.candidates.dropFirst()) : nil,
					words: options.includeWordGeometry
						? observation.words.map { Region.Word(text: $0.text, bounds: $0.boundingBox) } : nil
				)
			} : nil
		let output = ServiceResult(
			page: page, pageCount: loader.count, width: loaded.displayWidth, height: loaded.displayHeight,
			text: result.text, regions: regions
		)
		try writeResponse(ServiceResponse(result: output, error: nil), encoder: encoder)
		await Task.yield()
	}
}

private func writeResponse(_ response: some Encodable, encoder: JSONEncoder) throws {
	var payload = try encoder.encode(response)
	payload.append(0x0A)
	FileHandle.standardOutput.write(payload)
}

private func serviceUsageError(_ errorMessage: String) -> ServiceError {
	let message = """
		\(errorMessage)
		Usage: \(MacOcr.usageString(for: OCRCommand.self))
		  See 'mac-ocr ocr --help' for more information.
		"""
	return ServiceError(
		kind: "usage",
		code: "usage_error",
		message: message,
		exitCode: 64,
		stderr: "Error: \(message)"
	)
}

private func serviceError(_ error: any Error) -> ServiceError {
	if let error = error as? ValidationError {
		return serviceUsageError(error.message)
	}
	if let error = error as? UsageError {
		return serviceUsageError(error.message)
	}
	if MacOcr.exitCode(for: error) == .validationFailure {
		return serviceUsageError(MacOcr.message(for: error))
	}
	let message = error.localizedDescription
	return ServiceError(
		kind: "runtime",
		code: "batch_failed",
		message: message,
		exitCode: 1,
		stderr: "Error: \(message)"
	)
}

public enum OCRService {
	public static func run() async throws {
		let parentExitSource = DispatchSource.makeProcessSource(
			identifier: getppid(),
			eventMask: .exit,
			queue: .global(qos: .utility)
		)
		parentExitSource.setEventHandler { Darwin.exit(1) }
		parentExitSource.resume()
		defer { parentExitSource.cancel() }

		let decoder = JSONDecoder()
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys]

		while let line = readLine(strippingNewline: true) {
			if line.isEmpty {
				continue
			}
			do {
				let request = try decoder.decode(ServiceRequest.self, from: Data(line.utf8))
				try await serveDocument(request, encoder: encoder)
			} catch {
				try writeResponse(ServiceResponse(result: nil, error: serviceError(error)), encoder: encoder)
			}
		}
	}
}
