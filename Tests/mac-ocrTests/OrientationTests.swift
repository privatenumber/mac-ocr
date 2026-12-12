import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import MacOcrCore

@Suite struct OrientationTests {
	@Test func scaledPlurality() {
		var votes = OrientationVotes(width: 400, height: 100)
		#expect(votes.correction == nil)
		let start = CGPoint(x: 0.5, y: 0.5)
		votes.add(topLeft: start, topRight: CGPoint(x: 0.6, y: 0.8))
		#expect(votes.correction == 0)
		votes.add(topLeft: start, topRight: CGPoint(x: 0.4, y: 0.5))
		#expect(votes.correction == nil)
		votes.add(topLeft: start, topRight: CGPoint(x: 0.5, y: 0.2))
		votes.add(topLeft: start, topRight: CGPoint(x: 0.5, y: 0.1))
		#expect(votes.correction == 270)
	}

	@Test func displayCorrection() async throws {
		let directory = try InputMatrixSupport.makeTempDir("orientation")
		defer { try? FileManager.default.removeItem(atPath: directory) }
		let path = directory + "/scan.jpg"

		func correction(clockwise: Int, skew: Int = 0, exif: Int = 1, blank: Bool = false) async throws -> Int? {
			let sideways = clockwise % 180 != 0
			let width = sideways ? 480 : 800
			let height = sideways ? 800 : 480
			let context = try #require(
				CGContext(
					data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
					space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
			context.setFillColor(gray: 1, alpha: 1)
			context.fill(CGRect(x: 0, y: 0, width: width, height: height))
			if !blank {
				context.translateBy(x: CGFloat(width / 2), y: CGFloat(height / 2))
				context.rotate(by: -CGFloat(clockwise + skew) * .pi / 180)
				context.setFillColor(gray: 0, alpha: 1)
				for y in [-100, 0, 100] {
					InputMatrixSupport.drawText(
						"Document orientation example", at: CGPoint(x: -310, y: y), size: 42, in: context)
				}
			}
			try InputMatrixSupport.write(
				#require(context.makeImage()), to: path, type: .jpeg, properties: [kCGImagePropertyOrientation: exif])
			let data = try Data(contentsOf: URL(fileURLWithPath: path))
			return try await VisionGate.shared.withPermit {
				try await detectOrientation(data, languages: ["en-US"])
			}
		}

		for angle in [0, 90, 180, 270] {
			for skew in [-3, 0, 3] {
				#expect(try await correction(clockwise: angle, skew: skew) == (360 - angle) % 360)
			}
		}
		#expect(try await correction(clockwise: 90, exif: 8) == 0)
		#expect(try await correction(clockwise: 0, exif: 6) == 270)
		#expect(try await correction(clockwise: 0, blank: true) == nil)
	}
}
