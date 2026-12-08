import Foundation
import MacOcrCore
import Testing

/// Output-collision detection must treat paths that resolve to the same file
/// on macOS's default case-insensitive APFS as colliding, even when their
/// strings differ — otherwise a later write silently destroys an earlier
/// result.
@Suite(.serialized) struct OutputCollisionTests {

	private func makeTempDir() throws -> String {
		let tempDir = NSTemporaryDirectory() + "mac-ocr-collision-\(UUID().uuidString)"
		try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
		return tempDir
	}

	/// Inputs in different directories can differ only by case (`Report.pdf`
	/// and `report.pdf` coexist across directories), but the `[name]` template
	/// renders both to the same output file on a case-insensitive filesystem.
	@Test func searchablePdfRejectsCaseInsensitiveNameCollision() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let dirA = tempDir + "/a"
		let dirB = tempDir + "/b"
		try FileManager.default.createDirectory(atPath: dirA, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(atPath: dirB, withIntermediateDirectories: true)
		try Data().write(to: URL(fileURLWithPath: dirA + "/Report.pdf"))
		try Data().write(to: URL(fileURLWithPath: dirB + "/report.pdf"))

		let result = try TestSupport.run([
			"searchable-pdf", dirA + "/Report.pdf", dirB + "/report.pdf", "-o", "[name].ocr.pdf",
		])
		#expect(result.exitCode == 64, "stderr: \(result.stderr)")
		#expect(result.stderr.contains("same output"), "got: \(result.stderr)")
	}

	/// The `ocr` analysis path checks collisions at flush time across sources;
	/// names differing only by case must be caught there too instead of the
	/// second write overwriting the first with exit code 0.
	@Test func ocrRejectsCaseInsensitiveTemplateCollision() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let dirA = tempDir + "/a"
		let dirB = tempDir + "/b"
		try FileManager.default.createDirectory(atPath: dirA, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(atPath: dirB, withIntermediateDirectories: true)
		let fixture = try Data(contentsOf: URL(fileURLWithPath: TestSupport.fixturePath("hello.png")))
		try fixture.write(to: URL(fileURLWithPath: dirA + "/Report.png"))
		try fixture.write(to: URL(fileURLWithPath: dirB + "/report.png"))

		let result = try TestSupport.run([
			dirA + "/Report.png", dirB + "/report.png", "-o", tempDir + "/out/[name].txt",
		])
		#expect(result.exitCode == 1, "stderr: \(result.stderr)")
		#expect(result.stderr.contains("same path"), "got: \(result.stderr)")
	}

	@Test func collisionKeyResolvesSymlinkedParents() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let realDirectory = tempDir + "/real"
		let symlinkDirectory = tempDir + "/alias"
		try FileManager.default.createDirectory(atPath: realDirectory, withIntermediateDirectories: true)
		try FileManager.default.createSymbolicLink(atPath: symlinkDirectory, withDestinationPath: realDirectory)

		let realPath = realDirectory + "/nested/output.pdf"
		let aliasedPath = symlinkDirectory + "/nested/./output.pdf"

		#expect(outputCollisionKey(realPath) == outputCollisionKey(aliasedPath))
	}

	@Test func collisionKeyResolvesSymlinksBeforeParentTraversal() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let realDirectory = tempDir + "/real"
		let nestedDirectory = realDirectory + "/nested"
		let symlinkDirectory = tempDir + "/alias"
		try FileManager.default.createDirectory(atPath: nestedDirectory, withIntermediateDirectories: true)
		try FileManager.default.createSymbolicLink(atPath: symlinkDirectory, withDestinationPath: nestedDirectory)

		let inputPath = realDirectory + "/target.pdf"
		let aliasedPath = symlinkDirectory + "/../target.pdf"

		#expect(outputCollisionKey(inputPath) == outputCollisionKey(aliasedPath))
	}

	@Test func collisionKeyHandlesMissingComponentBeforeParentTraversal() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }

		let direct = tempDir + "/target.pdf"
		let viaMissing = tempDir + "/missing/../target.pdf"

		#expect(outputCollisionKey(direct) == outputCollisionKey(viaMissing))
	}

	@Test func collisionKeyDoesNotFollowFinalSymlink() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let target = tempDir + "/two.pdf"
		let link = tempDir + "/one.pdf"
		try Data().write(to: URL(fileURLWithPath: target))
		try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)

		#expect(outputCollisionKey(link) != outputCollisionKey(target))
		let inputKeys = inputPathCollisionKeys(for: [.file(link)])
		#expect(inputKeys.contains(outputCollisionKey(link)))
		#expect(inputKeys.contains(outputCollisionKey(target)))
	}

	@Test func ocrRejectsTemplateCollisionWhenDestinationWasSymlink() throws {
		let tempDir = try makeTempDir()
		defer { try? FileManager.default.removeItem(atPath: tempDir) }
		let dirA = tempDir + "/a"
		let dirB = tempDir + "/b"
		let outDir = tempDir + "/out"
		for dir in [dirA, dirB, outDir] {
			try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
		}
		let fixture = try Data(contentsOf: URL(fileURLWithPath: TestSupport.fixturePath("hello.png")))
		try fixture.write(to: URL(fileURLWithPath: dirA + "/Report.png"))
		try fixture.write(to: URL(fileURLWithPath: dirB + "/report.png"))
		let unrelated = tempDir + "/unrelated.txt"
		try Data("keep".utf8).write(to: URL(fileURLWithPath: unrelated))
		try FileManager.default.createSymbolicLink(atPath: outDir + "/Report.txt", withDestinationPath: unrelated)

		let result = try TestSupport.run([
			dirA + "/Report.png", dirB + "/report.png", "-o", outDir + "/[name].txt",
		])
		#expect(result.exitCode == 1, "stderr: \(result.stderr)")
		#expect(result.stderr.contains("same path"), "got: \(result.stderr)")
		#expect(try String(contentsOfFile: unrelated, encoding: .utf8) == "keep")
	}
}
