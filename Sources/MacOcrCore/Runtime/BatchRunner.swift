import Foundation

/// Serial runner for OCR batches: opens each source, loads pages lazily,
/// executes OCR, forwards results to `OCROutputWriter`, and accumulates
/// per-source/per-page failures without aborting remaining inputs.
public enum BatchRunner {
	public static func run(
		sources: [ImageSource],
		output: OCROutputWriter,
		resolvedPdfDpi: Int? = nil,
		pdfPassword: String? = nil,
		onProgress: ((_ sourceIndex: Int, _ source: ImageSource, _ page: Int, _ pageCount: Int) -> Void)? = nil,
		runPage: (VisionSession) async throws -> OCRResult
	) async throws {
		guard !sources.isEmpty else { return }

		var errorSink = ErrorSink()

		for (sourceIndex, source) in sources.enumerated() {
			let loader: ImageLoader
			do {
				loader = try await openSource(source, pdfDpi: resolvedPdfDpi, pdfPassword: pdfPassword)
			} catch {
				errorSink.report(error)
				continue
			}

			for pageIndex in 0..<loader.count {
				do {
					let loaded = try loader.load(pageIndex)
					let session = VisionSession(image: loaded.image, orientation: loaded.orientation)
					let result = try await runPage(session)
					try output.emit(
						result,
						source: source,
						page: pageIndex + 1,
						pageCount: loader.count,
						width: loaded.displayWidth,
						height: loaded.displayHeight
					)
				} catch {
					errorSink.report(error)
				}
				onProgress?(sourceIndex, source, pageIndex + 1, loader.count)
				await Task.yield()
			}

			do {
				try output.finishSource(loader: loader)
			} catch {
				errorSink.report(error)
			}
		}

		do {
			try output.finish()
		} catch {
			errorSink.report(error)
		}

		if errorSink.hadError {
			throw BatchRunFailure()
		}
	}
}
