import Foundation

/// Per-invocation stderr error accumulator for serial batch loops.
public struct ErrorSink {
	public private(set) var hadError = false

	public init() {}

	public mutating func report(_ error: any Error) {
		report(error.localizedDescription)
	}

	public mutating func report(_ message: String) {
		if isatty(STDERR_FILENO) != 0 {
			fputs("\r\u{1b}[K", stderr)
		}
		fputs("Error: \(message)\n", stderr)
		hadError = true
	}
}
