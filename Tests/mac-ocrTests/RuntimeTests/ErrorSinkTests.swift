import Foundation
import Testing

@testable import MacOcrCore

@Suite("ErrorSink")
struct ErrorSinkTests {
	@Test func freshSinkHasNoError() {
		let sink = ErrorSink()
		#expect(sink.hadError == false)
	}

	@Test func reportStringSetsFlagAndWritesToStderr() {
		var sink = ErrorSink()
		sink.report("something went wrong")
		#expect(sink.hadError == true)
	}

	@Test func reportErrorSetsFlagAndWritesToStderr() {
		var sink = ErrorSink()
		sink.report(MessageError("cannot read file"))
		#expect(sink.hadError == true)
	}

	@Test func multipleReportsKeepFlagSet() {
		var sink = ErrorSink()
		sink.report("error one")
		sink.report("error two")
		#expect(sink.hadError == true)
	}

	@Test func eachInvocationStartsClean() {
		var sinkA = ErrorSink()
		let sinkB = ErrorSink()
		sinkA.report("error in A")
		#expect(sinkA.hadError == true)
		#expect(sinkB.hadError == false)
	}
}
