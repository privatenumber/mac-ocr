// swift-tools-version: 6.0

import PackageDescription

let swiftSettings: [SwiftSetting] = [
	.enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
	name: "mac-ocr",
	platforms: [
		.macOS(.v10_15),
	],
	dependencies: [
		.package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
	],
	targets: [
		.executableTarget(name: "EmbedSkill"),
		.plugin(name: "SkillPlugin", capability: .buildTool(), dependencies: ["EmbedSkill"]),
		.target(
			name: "MacOcrCore",
			path: "Sources/MacOcrCore",
			swiftSettings: swiftSettings
		),
		.target(
			name: "MacOcrCLI",
			dependencies: [
				"MacOcrCore",
				.product(name: "ArgumentParser", package: "swift-argument-parser"),
			],
			path: "Sources/MacOcrCLI",
			swiftSettings: swiftSettings,
			plugins: ["SkillPlugin"]
		),
		.executableTarget(
			name: "mac-ocr",
			dependencies: [
				"MacOcrCLI",
			],
			path: "Sources/mac-ocr",
			swiftSettings: swiftSettings
		),
		.testTarget(
			name: "mac-ocrTests",
			dependencies: [
				"MacOcrCore",
				"MacOcrCLI",
				"mac-ocr",
			],
			path: "Tests/mac-ocrTests",
			exclude: ["Snapshots"],
			swiftSettings: swiftSettings
		),
	]
)
