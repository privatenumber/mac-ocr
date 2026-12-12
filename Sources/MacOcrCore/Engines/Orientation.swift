import Foundation
import Vision

struct OrientationVotes {
	let width: Int
	let height: Int
	private var counts: [Int: Int] = [:]

	init(width: Int, height: Int) {
		self.width = width
		self.height = height
	}

	mutating func add(topLeft: CGPoint, topRight: CGPoint) {
		// Vision's y-up line angle gives the clockwise correction in display pixels.
		let dx = (topRight.x - topLeft.x) * CGFloat(width)
		let dy = (topRight.y - topLeft.y) * CGFloat(height)
		let turns = Int((atan2(dy, dx) / (.pi / 2)).rounded())
		counts[(turns + 4) % 4 * 90, default: 0] += 1
	}

	var correction: Int? {
		let ranked = counts.sorted { $0.value > $1.value }
		guard let first = ranked.first, first.value != ranked.dropFirst().first?.value else { return nil }
		return first.key
	}
}

package func detectOrientation(_ data: Data, languages: [String]) async throws -> Int? {
	guard let loaded = loadImageFromData(data) else { throw MessageError("Cannot read image from input") }
	let session = VisionSession(image: loaded.image, orientation: loaded.orientation)
	let width = loaded.displayWidth
	let height = loaded.displayHeight
	return try await VisionRuntime.shared.run(session) { session in
		let request = VNRecognizeTextRequest()
		request.recognitionLevel = .accurate
		if !languages.isEmpty {
			request.recognitionLanguages = languages
		} else if #available(macOS 13, *) {
			request.automaticallyDetectsLanguage = true
		}
		try session.handler.perform([request])
		var votes = OrientationVotes(width: width, height: height)
		for observation in request.results ?? [] {
			guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { continue }
			votes.add(topLeft: observation.topLeft, topRight: observation.topRight)
		}
		return votes.correction
	}
}
