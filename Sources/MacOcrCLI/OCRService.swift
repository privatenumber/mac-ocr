import ArgumentParser
import Darwin
import Foundation
import MacOcrCore

private struct ServiceRequest: Decodable {
	let arguments: [String]
	let input: Data
	let password: String?
}

private struct ServiceError: Encodable {
	let kind: String
	let code: String?
	let message: String
	let exitCode: Int32?
	let stderr: String
}

private struct ServiceInputUsageError: LocalizedError {
	let errorDescription: String?
}

private struct ServiceResult: Encodable {
	let page: Int
	let pageCount: Int
	let width: Int
	let height: Int
	let text: String
	let observations: [Observation]
}

private struct ServiceResponse: Encodable {
	let result: ServiceResult?
	let error: ServiceError?
}

private func serviceResult(request: ServiceRequest) async throws -> ServiceResult {
	let command = try OCRCommand.parse(request.arguments + ["-"])
	let options = try command.recognition.buildOCROptions(
		regionOfInterest: try command.common.roi.map(parseRegionOfInterest),
		maxCandidates: command.maxCandidates
	)
	let loader = try openData(
		request.input,
		label: "stdin",
		pdfDpi: resolvedPdfDpi(command.common.pdfDpi),
		pdfPassword: request.password
	)
	guard loader.count == 1 else {
		throw ServiceInputUsageError(
			errorDescription: "Input has multiple pages. Use `ocr.pages()` to read them all."
		)
	}
	let loaded = try loader.load(0)
	let result = try await OCREngine.run(
		session: VisionSession(image: loaded.image, orientation: loaded.orientation),
		options: options
	)
	return ServiceResult(
		page: 1,
		pageCount: 1,
		width: loaded.displayWidth,
		height: loaded.displayHeight,
		text: result.text,
		observations: result.observations
	)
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
	if let error = error as? ServiceInputUsageError {
		return ServiceError(
			kind: "usage",
			code: nil,
			message: error.localizedDescription,
			exitCode: nil,
			stderr: ""
		)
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
			let response: ServiceResponse
			do {
				let request = try decoder.decode(ServiceRequest.self, from: Data(line.utf8))
				let result = try await serviceResult(request: request)
				response = ServiceResponse(result: result, error: nil)
			} catch {
				response = ServiceResponse(result: nil, error: serviceError(error))
			}
			var payload = try encoder.encode(response)
			payload.append(0x0A)
			FileHandle.standardOutput.write(payload)
		}
	}
}
