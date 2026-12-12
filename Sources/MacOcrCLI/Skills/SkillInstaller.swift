import Darwin
import Foundation
import MacOcrCore

struct SkillInstaller {
	let destination: URL
	private let manager = FileManager.default

	func apply(uninstall: Bool) throws -> String {
		// The parent stays in place while we rename the skill. Lock it before
		// inspecting the destination so waiters see the completed operation.
		let parent = destination.deletingLastPathComponent()
		if !uninstall {
			try manager.createDirectory(at: parent, withIntermediateDirectories: true)
		}
		let lock = open(parent.path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_CLOEXEC)
		guard lock != -1 else {
			let code = errno
			if uninstall && code == ENOENT { return "Not installed" }
			throw MessageError("Cannot lock \(parent.path): \(String(cString: strerror(code)))")
		}
		defer { close(lock) }

		let existing = try check(destination, allowLink: uninstall)
		if uninstall && !existing { return "Not installed" }
		if !uninstall && existing && isCurrent { return "Up to date" }

		let staged = parent.appendingPathComponent(".mac-ocr-\(UUID().uuidString)")
		let backup = parent.appendingPathComponent(".mac-ocr-\(UUID().uuidString).pending")
		if !uninstall {
			try manager.createDirectory(at: staged, withIntermediateDirectories: false)
		}
		defer { if !uninstall { try? manager.removeItem(at: staged) } }
		if !uninstall {
			for (path, content) in EmbeddedSkill.files {
				let file = staged.appendingPathComponent(path)
				try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
				try Data(content.utf8).write(to: file, options: .withoutOverwriting)
			}
		}

		// The lock is advisory. Recheck what we moved before deleting it.
		if existing { try move(destination, to: backup) }
		do {
			if existing, try !check(backup, allowLink: uninstall) {
				throw MessageError("Skill disappeared during update: \(destination.path)")
			}
			if !uninstall { try move(staged, to: destination) }
		} catch {
			if existing {
				do { try move(backup, to: destination) } catch {
					throw MessageError("Could not restore \(destination.path). Recover the previous entry at \(backup.path).")
				}
			}
			throw error
		}
		if existing { try manager.removeItem(at: backup) }
		if uninstall { return "Uninstalled" }
		return existing ? "Updated" : "Installed"
	}

	private func move(_ source: URL, to target: URL) throws {
		guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
			throw MessageError("Cannot move \(source.path) to \(target.path): \(String(cString: strerror(errno)))")
		}
	}

	private func check(_ url: URL, allowLink: Bool) throws -> Bool {
		let attributes: [FileAttributeKey: Any]
		do {
			attributes = try manager.attributesOfItem(atPath: url.path)
		} catch CocoaError.fileReadNoSuchFile {
			return false
		}
		let type = attributes[.type] as? FileAttributeType
		if allowLink && type == .typeSymbolicLink { return true }
		let file = url.appendingPathComponent("SKILL.md")
		guard type == .typeDirectory,
			(try? manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType) == .typeRegular,
			let text = try? String(contentsOf: file, encoding: .utf8), matchesName(text)
		else {
			throw MessageError("Refusing to replace or remove \(url.path): expected a mac-ocr skill directory.")
		}
		return true
	}

	private func matchesName(_ content: String) -> Bool {
		let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
		guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return false }
		let names = lines[1..<end].filter { $0.hasPrefix("name:") }
		guard names.count == 1, let name = names.first else { return false }
		return ["mac-ocr", "'mac-ocr'", "\"mac-ocr\""].contains(name.dropFirst(5).trimmingCharacters(in: .whitespaces))
	}

	private var isCurrent: Bool {
		guard let paths = try? manager.subpathsOfDirectory(atPath: destination.path) else { return false }
		var expected = Set(EmbeddedSkill.files.keys)
		for path in paths {
			let file = destination.appendingPathComponent(path)
			let type = try? manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
			if type == .typeDirectory && expectedDirectory(path) { continue }
			guard type == .typeRegular, let content = EmbeddedSkill.files[path],
				(try? Data(contentsOf: file)) == Data(content.utf8)
			else { return false }
			expected.remove(path)
		}
		return expected.isEmpty
	}

	private func expectedDirectory(_ path: String) -> Bool {
		EmbeddedSkill.files.keys.contains { $0.hasPrefix(path + "/") }
	}
}
