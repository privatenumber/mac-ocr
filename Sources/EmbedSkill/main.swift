import Foundation

let root = CommandLine.arguments[1]
let output = CommandLine.arguments[2]
var source = "enum EmbeddedSkill {\nstatic let files = [\n"
for path in CommandLine.arguments.dropFirst(3) {
	let attributes = try FileManager.default.attributesOfItem(atPath: path)
	let type = attributes[.type] as? FileAttributeType
	if type == .typeDirectory { continue }
	guard type == .typeRegular else { fatalError("Expected a regular skill file: \(path)") }
	let name = String(path.dropFirst(root.count + 1))
	let text = try String(contentsOfFile: path, encoding: .utf8)
	source += "\(String(reflecting: name)): \(String(reflecting: text)),\n"
}
source += "]\n}\n"
try source.write(toFile: output, atomically: true, encoding: .utf8)
