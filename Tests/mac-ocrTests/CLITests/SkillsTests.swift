import Foundation
import Testing

@Suite struct SkillsTests {
	private let source = TestSupport.packageRoot.appendingPathComponent("skills/mac-ocr/SKILL.md")
	private let manager = FileManager.default

	@Test func readsBundle() throws {
		let content = try Data(contentsOf: source)
		let result = try TestSupport.run(["skills"])
		#expect(result.exitCode == 0)
		#expect(result.stdoutData.starts(with: content))
		#expect(result.stderr.isEmpty)
		let file = try TestSupport.run(["skills", "SKILL.md"])
		#expect(file.stdoutData == content)
	}

	@Test(arguments: [
		["../README.md"], ["/etc/hosts"], ["-i"], ["--install", "unknown"],
		["--global"], ["--install", "./skills", "-g"], ["--install", "--uninstall"],
	])
	func rejectsInvalidUsage(arguments: [String]) throws {
		let result = try TestSupport.run(["skills"] + arguments)
		#expect(result.exitCode == 64)
		#expect(result.stdout.isEmpty)
	}

	@Test func resolvesTargets() throws {
		let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try manager.createDirectory(at: root, withIntermediateDirectories: false)
		defer { try? manager.removeItem(at: root) }
		let environment = ["HOME": root.path, "AI_AGENT": "claude-code", "CLAUDE_CONFIG_DIR": root.path + "/config"]
		let project = try TestSupport.run(["skills", "--install"], environment: environment, directory: root)
		#expect(project.exitCode == 0)
		#expect(project.stdout.isEmpty)
		let global = try TestSupport.run(
			["skills", "--install", "claude", "--install", "codex", "--install", "cursor", "-g"],
			environment: environment, directory: root
		)
		#expect(global.exitCode == 0)
		#expect(global.stderr.split(separator: "\n").count == 2)
		for path in [".claude", "config", ".agents"] {
			let file = root.appendingPathComponent("\(path)/skills/mac-ocr/SKILL.md")
			#expect(try Data(contentsOf: file) == Data(contentsOf: source))
		}
	}

	@Test func concurrentUpdatesReplaceOneCopy() throws {
		let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		let file = root.appendingPathComponent("mac-ocr/SKILL.md")
		try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		defer { try? manager.removeItem(at: root) }
		let content = try Data(contentsOf: source)
		try (content + Data("old".utf8)).write(to: file)

		let processes = try (0..<12).map { _ in
			let process = Process()
			process.executableURL = TestSupport.binaryURL
			process.arguments = ["skills", "--install", root.path]
			let status = Pipe()
			process.standardError = status
			try process.run()
			return (process, status)
		}
		let statuses = processes.map { process, status in
			let output = String(decoding: status.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
			process.waitUntilExit()
			#expect(process.terminationStatus == 0, "\(output)")
			return output.prefix(while: { $0 != ":" })
		}
		#expect(statuses.count(where: { $0 == "Updated" }) == 1)
		#expect(statuses.count(where: { $0 == "Up to date" }) == 11)
		#expect(try manager.contentsOfDirectory(atPath: root.path) == ["mac-ocr"])
		#expect(try Data(contentsOf: file) == content)
	}

	@Test func managesOnlyMatchingSkills() throws {
		let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? manager.removeItem(at: root) }
		let destination = root.appendingPathComponent("mac-ocr")
		let file = destination.appendingPathComponent("SKILL.md")
		let install = ["skills", "--install", root.path]
		let uninstall = ["skills", "--uninstall", root.path]
		#expect(try TestSupport.run(uninstall).stderr.contains("Not installed:"))
		#expect(!manager.fileExists(atPath: root.path))
		#expect(try TestSupport.run(install).stderr.contains("Installed:"))
		#expect(try TestSupport.run(install).stderr.contains("Up to date:"))
		try "---\nname: mac-ocr\n---\nold".write(to: file, atomically: true, encoding: .utf8)
		#expect(try TestSupport.run(install).stderr.contains("Updated:"))
		#expect(try Data(contentsOf: file) == Data(contentsOf: source))
		#expect(try TestSupport.run(uninstall).stderr.contains("Uninstalled:"))
		#expect(!manager.fileExists(atPath: destination.path))
		try manager.createDirectory(at: destination, withIntermediateDirectories: false)
		let unrelated = "---\nname: another\n---\nname: mac-ocr"
		try unrelated.write(to: file, atomically: true, encoding: .utf8)
		#expect(try TestSupport.run(install).exitCode == 1)
		#expect(try TestSupport.run(uninstall).exitCode == 1)
		#expect(try String(contentsOf: file, encoding: .utf8) == unrelated)
		try manager.copyItem(at: source, to: root.appendingPathComponent("original"))
		try manager.removeItem(at: file)
		try manager.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("original"))
		#expect(try TestSupport.run(uninstall).exitCode == 1)
		try manager.removeItem(at: destination)
		try manager.createSymbolicLink(at: destination, withDestinationURL: root)
		#expect(try TestSupport.run(install).exitCode == 1)
		#expect(try TestSupport.run(uninstall).stderr.contains("Uninstalled:"))
		#expect(manager.fileExists(atPath: root.appendingPathComponent("original").path))
		#expect(try TestSupport.run(uninstall).stderr.contains("Not installed:"))
	}
}
