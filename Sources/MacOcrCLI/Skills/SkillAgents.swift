import Darwin
import Foundation
import MacOcrCore

struct SkillAgents {
	static let names = ["agents", "amp", "claude", "codex", "copilot", "cursor", "gemini", "goose", "opencode", "pi"]
	private let environment = ProcessInfo.processInfo.environment.filter { !$0.value.isEmpty }

	func detect() -> String? {
		if let value = environment["AI_AGENT"] {
			let name = String(value.lowercased().prefix { $0 != "_" })
			switch name {
			case "claude-code": return "claude"
			case "github-copilot", "github-copilot-cli": return "copilot"
			case "cursor-cli": return "cursor"
			case "gemini-cli": return "gemini"
			default: return Self.names.contains(name) ? name : nil
			}
		}
		func has(_ keys: String...) -> Bool { keys.contains { environment[$0] != nil } }
		if has("CLAUDECODE", "CLAUDE_CODE") { return "claude" }
		if has("CODEX_SANDBOX", "CODEX_CI", "CODEX_THREAD_ID") { return "codex" }
		if has("GEMINI_CLI") { return "gemini" }
		if has("CURSOR_AGENT") || environment["CURSOR_EXTENSION_HOST_ROLE"] == "agent-exec" { return "cursor" }
		if environment["OPENCODE"] == "1" || has("OPENCODE_CLIENT") { return "opencode" }
		if has("COPILOT_MODEL", "COPILOT_ALLOW_ALL", "COPILOT_GITHUB_TOKEN") { return "copilot" }
		return nil
	}

	func directory(for target: String, global: Bool) throws -> URL {
		let home = environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
		if target.hasPrefix(".") || target.contains("/") || target == "~" {
			guard !global else { throw UsageError("Cannot combine --global with a directory path.") }
			if target == "~" { return home }
			if target.hasPrefix("~/") { return home.appendingPathComponent(String(target.dropFirst(2))) }
			return URL(fileURLWithPath: target).standardizedFileURL
		}
		guard Self.names.contains(target) else {
			throw UsageError("Unknown agent '\(target)'. Use \(Self.names.joined(separator: ", ")) or a directory such as ./skills.")
		}
		if global, target == "claude", let config = environment["CLAUDE_CONFIG_DIR"] {
			return URL(fileURLWithPath: config).appendingPathComponent("skills")
		}
		let root = global ? home : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
		return root.appendingPathComponent(target == "claude" ? ".claude/skills" : ".agents/skills")
	}

	func select() throws -> [String] {
		guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else {
			throw UsageError("Interactive selection requires a terminal. Specify an agent or directory instead.")
		}
		let menu = Self.names.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
		FileHandle.standardError.write(Data("\(menu)\nChoose agents by number (comma-separated, Enter to cancel): ".utf8))
		guard let line = readLine(), !line.isEmpty else { return [] }
		return try line.components(separatedBy: ",").map { value in
			guard let number = Int(value.trimmingCharacters(in: .whitespaces)), (1...Self.names.count).contains(number) else {
				throw UsageError("Expected an agent number from 1 to \(Self.names.count).")
			}
			return Self.names[number - 1]
		}
	}
}
