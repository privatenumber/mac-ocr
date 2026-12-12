import Foundation
import PackagePlugin

@main
struct SkillPlugin: BuildToolPlugin {
	func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
		let root = context.package.directoryURL.appendingPathComponent("skills/mac-ocr")
		let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted().map {
			root.appendingPathComponent($0)
		}
		let output = context.pluginWorkDirectoryURL.appendingPathComponent("EmbeddedSkill.swift")
		return [
			.buildCommand(
				displayName: "Embed the mac-ocr skill",
				executable: try context.tool(named: "EmbedSkill").url,
				arguments: [root.path, output.path] + files.map(\.path),
				inputFiles: [root] + files,
				outputFiles: [output]
			)
		]
	}
}
