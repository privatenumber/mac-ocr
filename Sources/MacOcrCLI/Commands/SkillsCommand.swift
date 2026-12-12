import ArgumentParser
import Foundation
import MacOcrCore

struct SkillsCommand: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "skills",
		abstract: "Read, install, or uninstall the bundled mac-ocr agent skill.",
		discussion: """
			Print SKILL.md and a file index, or read one file by relative path.
			With --install or --uninstall, specify agents or skills directories.
			Omit the target to detect the calling agent.

			mac-ocr skills SKILL.md
			mac-ocr skills --install claude -g
			mac-ocr skills --install ./skills
			mac-ocr skills -i
			mac-ocr skills --uninstall claude

			Agents: \(SkillAgents.names.joined(separator: ", "))
			"""
	)

	@Flag(help: "Install or update the skill.") var install = false
	@Flag(help: "Remove the skill.") var uninstall = false
	@Flag(name: .shortAndLong, help: "Use user-level agent directories instead of the current project.")
	var global = false
	@Flag(name: .shortAndLong, help: "Choose agents interactively (defaults to install).")
	var interactive = false
	@Argument(help: "A bundled file to read, or installation targets.") var targets: [String] = []

	func run() throws {
		guard install || uninstall || interactive else {
			guard !global, targets.count <= 1 else { throw UsageError("Expected at most one skill file and no --global.") }
			try printSkill()
			return
		}
		guard !(install && uninstall) else { throw UsageError("Cannot combine --install and --uninstall.") }
		let agents = SkillAgents()
		var names = targets
		if interactive {
			guard names.isEmpty else { throw UsageError("Cannot combine -i with explicit targets.") }
			names = try agents.select()
		} else if names.isEmpty {
			guard let agent = agents.detect() else {
				throw UsageError("Could not detect the calling agent. Specify an agent or directory, or use -i.")
			}
			names = [agent]
		}
		let directories = try names.map { try agents.directory(for: $0, global: global) }
		var seen = Set<String>()
		for directory in directories where seen.insert(directory.resolvingSymlinksInPath().path).inserted {
			let destination = directory.appendingPathComponent("mac-ocr")
			let status = try SkillInstaller(destination: destination).apply(uninstall: uninstall)
			FileHandle.standardError.write(Data("\(status): \(destination.path)\n".utf8))
		}
	}

	private func printSkill() throws {
		let file = targets.first ?? "SKILL.md"
		guard let content = EmbeddedSkill.files[file] else {
			throw UsageError("Unknown skill file: \(file). Run 'mac-ocr skills' to list files.")
		}
		print(content, terminator: "")
		let others = EmbeddedSkill.files.keys.filter { $0 != "SKILL.md" }.sorted()
		if targets.isEmpty && !others.isEmpty {
			print("\nFiles (read with mac-ocr skills <file>):")
			for path in others { print("  \(path)") }
		}
	}
}
