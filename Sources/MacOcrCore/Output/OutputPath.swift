import Foundation

// MARK: - OutputMode

/// How command output should be routed when `--output` / `-o` is set.
///
/// The mode is derived from the flag's presence and value:
///
/// | Flag form                    | Mode       |
/// |------------------------------|------------|
/// | absent                       | `.off`     |
/// | `-o dir/` / `--output dir/` | `.directory(dir)` |
/// | `-o existing-dir`               | `.directory(existing-dir)` |
/// | `-o '[template]'`            | `.template(parsed)` |
/// | `-o path`                    | `.static(path)` |
public enum OutputMode: Sendable {
	/// No output flag — results go to stdout.
	case off
	/// Write into a named directory using the default filename pattern.
	case directory(String)
	/// Write using a custom template string.
	case template(OutputTemplate)
	/// Write to a single fixed path (single-input only).
	case `static`(String)
}

// MARK: - Disambiguation

/// Parse the string value passed to `--output` / `-o` into an `OutputMode`.
///
/// Disambiguation order (documented in the CLI reference):
/// 1. Contains a known `[placeholder]` → template mode
/// 2. Ends with `/` or names an existing directory → directory mode
/// 3. Otherwise                                   → static mode
public func parseOutputValue(_ value: String) throws -> OutputMode {
	if isTemplateString(value) {
		let template = try OutputTemplate(template: value)
		return .template(template)
	}

	// Detect malformed placeholder syntax, e.g. `[[name]]` or `[na me]`.
	// These contain `[` but no valid `[identifier]` was recognised, which
	// almost certainly indicates a typo rather than an intentional literal `[`.
	if hasMalformedPlaceholder(value) {
		let valid = OutputTemplate.validPlaceholderNames.joined(separator: ", ")
		throw MessageError(
			"Malformed template: '\(value)' contains '[' but no valid placeholder was found. " + "Valid placeholders: \(valid). "
				+ "Literal '[' in output paths is not supported in template mode — use a path without brackets for static or directory mode."
		)
	}

	if value.hasSuffix("/") {
		return .directory(value)
	}

	var isDirectory = ObjCBool(false)
	if FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory), isDirectory.boolValue {
		return .directory(value)
	}

	return .static(value)
}

// MARK: - Path resolver

/// Resolve the concrete output file path for a single page result.
///
/// This is the single source of truth for path computation for both the
/// `ocr` analysis output and `searchable-pdf` artifacts.
///
/// **Pure**: no filesystem side effects, so it is safe to call from
/// `validate()` (collision checks) without leaving directories behind on
/// failure. Writers call `ensureParentDirectory(forFile:)` before writing.
///
/// - Parameters:
///   - mode:            The resolved output mode.
///   - sourcePath:      Local input path or URL-derived filename (nil for stdin/buffer).
///   - page:            1-based page number.
///   - pageCount:       Total page count for this source.
///   - outputExtension: File extension including leading dot (e.g. `".png"`, `".txt"`).
/// - Returns: The resolved output path string.
public func resolveOutputPath(
	mode: OutputMode,
	sourcePath: String?,
	page: Int,
	pageCount: Int,
	outputExtension: String
) throws -> String {
	switch mode {
	case .off:
		preconditionFailure("resolveOutputPath called with mode .off — caller should write to stdout")

	case .directory(let directory):
		guard let sourcePath else {
			throw MessageError("--output cannot be used with stdin input")
		}
		// The full basename (extension included) is kept deliberately:
		// `a.png` and `a.jpg` in one batch must not collide on `a.txt`.
		let basename = URL(fileURLWithPath: sourcePath).lastPathComponent
		let pagePart = pageCount > 1 ? ".page-\(page)" : ""
		let filename = basename + pagePart + outputExtension
		return URL(fileURLWithPath: directory).appendingPathComponent(filename).path

	case .template(let template):
		let context = OutputTemplate.Context(
			sourcePath: sourcePath,
			page: page,
			pageCount: pageCount
		)
		return try template.render(context: context)

	case .static(let path):
		return path
	}
}

/// Create the parent directory of `path` if needed — the materializing half
/// of `resolveOutputPath`, called by writers immediately before writing.
public func ensureParentDirectory(forFile path: String) throws {
	let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
	if parent.path != "." && parent.path != "" {
		try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
	}
}

// MARK: - Collision detection

/// Conservative key for output-collision detection. It resolves redundant
/// components and symlinked parent directories, then case-folds for macOS's
/// default APFS. The final path component is not followed because atomic writes
/// replace the destination entry rather than writing through it. This is not a
/// general filesystem identity algorithm. Case-sensitive volumes can receive a
/// fail-closed collision error.
public func outputCollisionKey(_ path: String) -> String {
	collisionKey(path, resolveFinalSymlink: false)
}

private func collisionKey(_ path: String, resolveFinalSymlink: Bool) -> String {
	let fileManager = FileManager.default
	let absolutePath =
		path.hasPrefix("/")
		? path
		: fileManager.currentDirectoryPath + "/" + path
	let components = absolutePath.split(separator: "/").map(String.init)
	var current = URL(fileURLWithPath: "/")
	for (index, component) in components.enumerated() {
		if component == "." { continue }
		if component == ".." {
			if fileManager.fileExists(atPath: current.path) {
				current = current.resolvingSymlinksInPath()
			}
			if current.path != "/" {
				current.deleteLastPathComponent()
			}
			continue
		}
		current.appendPathComponent(component)
		let isFinal = index == components.count - 1
		if !isFinal || resolveFinalSymlink, fileManager.fileExists(atPath: current.path) {
			current = current.resolvingSymlinksInPath()
		}
	}
	return current.path.lowercased()
}

/// Returns collision keys for local file inputs (both the input's own path and
/// its symlink target, if any). URLs and stdin do not name a local path that a
/// CLI output can replace.
public func inputPathCollisionKeys(for sources: [ImageSource]) -> Set<String> {
	var keys: Set<String> = []
	for source in sources {
		guard case .file(let path) = source else { continue }
		keys.insert(collisionKey(path, resolveFinalSymlink: false))
		keys.insert(collisionKey(path, resolveFinalSymlink: true))
	}
	return keys
}

/// Reject output paths that would replace a local input from this invocation.
/// Existing files outside the input set remain valid output destinations.
public func validateOutputPathsDoNotReplaceInputs(_ outputPaths: [String], inputPathKeys: Set<String>) throws {
	for outputPath in outputPaths {
		guard !inputPathKeys.contains(outputCollisionKey(outputPath)) else {
			throw MessageError("Output path '\(outputPath)' would overwrite an input. Choose an output path outside the input set.")
		}
	}
}
