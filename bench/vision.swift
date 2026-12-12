// Standalone macOS 15+ probe. See notes/mac-ocr/vision-scaling.md.
import Foundation
import Vision

struct Observation: Equatable {
	let text: String
	let bounds: CGRect
}

func legacy(_ image: CGImage) throws -> [Observation] {
	let request = VNRecognizeTextRequest()
	request.automaticallyDetectsLanguage = true
	try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
	return request.results!.map {
		Observation(text: $0.topCandidates(1)[0].string, bounds: $0.boundingBox)
	}
}

func modern(_ image: CGImage, height: Float) async throws -> [Observation] {
	var request = RecognizeTextRequest()
	request.automaticallyDetectsLanguage = true
	request.minimumTextHeightFraction = height
	return try await request.perform(on: image, orientation: .up).map {
		Observation(text: $0.topCandidates(1)[0].string, bounds: $0.boundingBox.cgRect)
	}
}

func footprint(_ pid: pid_t) -> UInt64 {
	var usage = rusage_info_v0()
	let status = withUnsafeMutablePointer(to: &usage) { pointer in
		pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
			proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
		}
	}
	precondition(status == 0)
	return usage.ri_phys_footprint
}

struct Service {
	let process = Process()
	let input = Pipe()
	let output = Pipe()

	init() throws {
		process.executableURL = URL(fileURLWithPath: "bin/mac-ocr")
		process.arguments = ["--service"]
		process.standardInput = input
		process.standardOutput = output
		try process.run()
	}

	func recognize(_ path: String) async throws -> String {
		struct Response: Decodable {
			struct Page: Decodable { let text: String }
			let result: Page
		}
		let data = try JSONSerialization.data(withJSONObject: [
			"arguments": [String](), "path": path, "regions": false, "includeWordBounds": false,
		])
		try input.fileHandleForWriting.write(contentsOf: data + [10])
		// Exactly one response per single-image request. No pipelining.
		for try await line in output.fileHandleForReading.bytes.lines {
			return try JSONDecoder().decode(Response.self, from: Data(line.utf8)).result.text
		}
		throw CocoaError(.fileReadUnknown)
	}
}

func measure(_ mode: String, width: Int, paths: [String], count: Int) async throws {
	let images = paths.map { path in
		CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!, 0, nil)!
	}
	let height = VNRecognizeTextRequest().minimumTextHeight
	if mode == "compare" {
		for (path, image) in zip(paths, images) {
			let reference = try legacy(image)
			let defaults = try await modern(image, height: RecognizeTextRequest().minimumTextHeightFraction)
			let matched = try await modern(image, height: height)
			let row = [
				path, String(defaults.count), String(reference == matched),
				reference.map(\.text).joined(separator: "\n"), matched.map(\.text).joined(separator: "\n"),
			]
			print(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
		}
		return
	}

	var services: [Service] = []
	defer {
		for service in services { service.input.fileHandleForWriting.closeFile() }
		for service in services { service.process.waitUntilExit() }
	}
	if mode == "service" {
		for _ in 0..<width { services.append(try Service()) }
	}
	let workers = services
	let pids = workers.isEmpty ? [getpid()] : workers.map(\.process.processIdentifier)
	@Sendable func recognize(_ slot: Int, _ index: Int) async throws -> String {
		switch mode {
		case "service": return try await workers[slot].recognize(paths[index])
		case "legacy": return try legacy(images[index]).map(\.text).joined(separator: "\n")
		case "modern": return try await modern(images[index], height: height).map(\.text).joined(separator: "\n")
		default: fatalError("Expected compare, service, legacy or modern")
		}
	}
	var expected: [String] = []
	for slot in 0..<width {
		for index in paths.indices {
			let text = try await recognize(slot, index)
			precondition(!text.isEmpty)
			if slot == 0 { expected.append(text) }
			precondition(text == expected[index])
		}
	}
	var samples: [Double] = []
	var peak: UInt64 = 0
	let start = ProcessInfo.processInfo.systemUptime
	try await withThrowingTaskGroup(of: (Int, Double).self) { group in
		let reference = expected
		func submit(_ slot: Int, _ index: Int) {
			group.addTask {
				let before = ProcessInfo.processInfo.systemUptime
				let text = try await recognize(slot, index)
				let elapsed = ProcessInfo.processInfo.systemUptime - before
				precondition(text == reference[index])
				return (slot, elapsed)
			}
		}
		for slot in 0..<width { submit(slot, slot % paths.count) }
		for try await (slot, elapsed) in group {
			samples.append(elapsed)
			peak = max(peak, pids.reduce(0) { $0 + footprint($1) })
			let next = samples.count + width - 1
			if next < count { submit(slot, next % paths.count) }
		}
	}
	let seconds = ProcessInfo.processInfo.systemUptime - start
	samples.sort()
	print(
		mode, width,
		String(
			format: "%.2f/s p50 %.1f ms p95 %.1f ms sampled %.1f MiB",
			Double(count) / seconds, samples[(count - 1) / 2] * 1000,
			samples[(count * 95 - 1) / 100] * 1000, Double(peak) / 1_048_576))
}

let arguments = CommandLine.arguments
guard arguments.count > 4, ["compare", "legacy", "modern", "service"].contains(arguments[1]),
	let width = Int(arguments[2]), let count = Int(arguments[3]), width > 0, width <= count,
	arguments[1] != "legacy" || width == 1
else {
	print("Usage: vision-bench compare|legacy|modern|service WIDTH COUNT IMAGE... (legacy requires width 1)")
	exit(2)
}
try await measure(arguments[1], width: width, paths: Array(arguments.dropFirst(4)), count: count)
