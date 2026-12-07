#!/usr/bin/env swift
// Usage: swift scripts/generate-quality-fixtures.swift; commit the generated inputs and correct text.

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let fixturesDir = URL(fileURLWithPath: #filePath)
	.deletingLastPathComponent()
	.deletingLastPathComponent()
	.appendingPathComponent("Tests/quality/fixtures")
try FileManager.default.createDirectory(at: fixturesDir, withIntermediateDirectories: true)

struct Block {
	let text: String
	let rectangle: CGRect
	let size: CGFloat
	var alignment: CTTextAlignment = .left
}

func draw(_ blocks: [Block], in context: CGContext, height: CGFloat, name: String) {
	for block in blocks {
		var alignment = block.alignment
		let paragraph = withUnsafePointer(to: &alignment) { pointer in
			let setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
			return CTParagraphStyleCreate([setting], 1)
		}
		let text = NSAttributedString(string: block.text, attributes: [
			NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, block.size, nil),
			NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
			NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
		])
		let rectangle = CGRect(x: block.rectangle.minX, y: height - block.rectangle.maxY, width: block.rectangle.width, height: block.rectangle.height)
		let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: rectangle, transform: nil), nil)
		guard CTFrameGetVisibleStringRange(frame).length == (block.text as NSString).length else {
			fatalError("Truncated text in \(name)")
		}
		CTFrameDraw(frame, context)
	}
}

func writeText(_ blocks: [Block], name: String) throws {
	try (blocks.map(\.text).joined(separator: "\n\n") + "\n").write(to: fixturesDir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
}

func writePNG(name: String, width: Int, height: Int, blocks: [Block], rules: [CGRect] = []) throws {
	guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
		fatalError("Could not create \(name)")
	}
	context.setFillColor(CGColor(gray: 1, alpha: 1))
	context.fill(CGRect(x: 0, y: 0, width: width, height: height))
	draw(blocks, in: context, height: CGFloat(height), name: name)
	context.setStrokeColor(CGColor(gray: 0, alpha: 1))
	context.setLineWidth(2)
	for rule in rules {
		context.stroke(CGRect(x: rule.minX, y: CGFloat(height) - rule.maxY, width: rule.width, height: rule.height))
	}
	let data = NSMutableData()
	guard let image = context.makeImage(),
		let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
	else { fatalError("Could not encode \(name)") }
	CGImageDestinationAddImage(destination, image, nil)
	guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(name)") }
	let encoded = data as Data
	var png = Data(encoded.prefix(8))
	var offset = 8
	while offset < encoded.count {
		let length = encoded[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
		let end = offset + length + 12
		let type = String(decoding: encoded[offset + 4..<offset + 8], as: UTF8.self)
		if ["IHDR", "IDAT", "IEND"].contains(type) {
			png.append(encoded[offset..<end])
		}
		offset = end
	}
	try png.write(to: fixturesDir.appendingPathComponent("\(name).png"))
	try writeText(blocks, name: name)
}

let garden = "The garden team meets beside the eastern gate every Tuesday morning. Clara checks the seed trays while Owen fills the watering cans from the covered tank. Each bed has a wooden label with the plant name and the date it was planted. The team records rainfall before deciding which beds need water. Young carrots grow along the fence where the soil stays loose. Beans climb a set of tall poles near the tool shed. Visitors can follow the gravel path without stepping on the roots. At noon the volunteers gather their tools and count the empty pots. They leave a clear note for the afternoon team about any plants that need attention. A small basket holds ripe tomatoes for the kitchen. Nothing is picked before the recorder has checked its label. This careful routine helps new volunteers learn the work and keeps the harvest records useful throughout the growing season."
let library = "The library opens its reading room at nine each morning. Martin places the daily papers on a wide table beside the windows. Sofia sorts returned books into separate carts for history, science, travel, and fiction. A blue card marks every shelf that needs a closer check. Readers may reserve a quiet desk by writing their initials on the board. The desk lamps have warm bulbs that make small print easier to read. During the lunch break a volunteer checks that every chair is back in place. Lost bookmarks go into a shallow tray at the front counter. Staff keep a written list of damaged covers so repairs can be planned for Friday. Children choose stories from the low shelves near the entrance. The final visitor leaves before the evening bell rings. Staff then close the windows, collect the loose papers, and prepare the room for another busy day of reading."
let harbor = "The harbor office receives a weather report before the first boat leaves. Nadia writes the wind speed and water level in a bound notebook. Ellis checks each radio and places fresh charts on the planning table. The crews collect their supplies from numbered lockers beside the dock. A green flag shows that the outer channel is open. Boats pass the stone marker slowly to protect the workers on the floating platform. The repair team counts spare ropes and checks the lights along the eastern pier. At midday a delivery brings timber for the new shelter. Every bundle is measured before it is carried into the store. A visiting crew asks for directions to the fuel station. Nadia draws a simple route and explains where they can wait safely. Before sunset the last boat returns and its crew reports the distance traveled. The office files the notes and locks the cabinet."
let museum = "The museum prepares a new display about everyday tools from local farms. Grace arranges the wooden handles on a clean cloth while Victor checks the labels. Each object has a short description that explains its purpose in plain language. The oldest item is a brass scale once used in the village market. A nearby photograph shows a family measuring grain beside a stone barn. Visitors can compare the scale with a modern model on the next shelf. The lighting team moves one lamp to remove a reflection from the glass. School groups will receive a simple worksheet at the front desk. The questions ask them to notice shapes, materials, and signs of wear. Staff test the route through the room before opening the doors. They leave enough space for a group to gather at each case. At closing time the guides collect the worksheets and record which questions visitors asked most."

func columns(heading: String, left: String, right: String) -> [Block] {
	[
		Block(text: heading, rectangle: CGRect(x: 120, y: 120, width: 1460, height: 100), size: 48),
		Block(text: left, rectangle: CGRect(x: 120, y: 300, width: 690, height: 1780), size: 28),
		Block(text: right, rectangle: CGRect(x: 890, y: 300, width: 690, height: 1780), size: 28),
	]
}
let firstColumns = columns(heading: "Notes from the Garden and Library", left: garden, right: library)

let rows = [
	["Product", "Units", "Price", "Amount"],
	["Pencils", "12", "2.50", "30.00"],
	["Folders", "8", "4.25", "34.00"],
	["Markers", "6", "3.75", "22.50"],
	["Notebooks", "15", "6.20", "93.00"],
	["Erasers", "20", "1.40", "28.00"],
]
var cells: [Block] = []
var rules: [CGRect] = []
for (row, values) in rows.enumerated() {
	for (column, value) in values.enumerated() {
		let rectangle = CGRect(x: 110 + column * 370, y: 100 + row * 150, width: 370, height: 150)
		rules.append(rectangle)
		cells.append(Block(text: value, rectangle: rectangle.insetBy(dx: 24, dy: 44), size: 32))
	}
}
try writePNG(name: "table", width: 1700, height: 1100, blocks: cells, rules: rules)
try (rows.map { $0.joined(separator: " ") }.joined(separator: "\n\n") + "\n").write(to: fixturesDir.appendingPathComponent("table.txt"), atomically: true, encoding: .utf8)

let small = [garden, library, harbor, museum].enumerated().map { index, text in
	Block(text: text, rectangle: CGRect(x: 180, y: 300 + index * 650, width: 2190, height: 480), size: 16)
}
try writePNG(name: "small-text-large-page", width: 2550, height: 3300, blocks: small)

var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
guard let consumer = CGDataConsumer(url: fixturesDir.appendingPathComponent("two-column-pages.pdf") as CFURL),
	let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
else { fatalError("Could not create two-column-pages.pdf") }
let pages = [firstColumns, columns(heading: "Reports from the Harbor and Museum", left: harbor, right: museum)]
for blocks in pages {
	pdf.beginPDFPage(nil)
	pdf.setFillColor(CGColor(gray: 1, alpha: 1))
	pdf.fill(mediaBox)
	pdf.saveGState()
	pdf.scaleBy(x: 612 / 1700, y: 792 / 2200)
	draw(blocks, in: pdf, height: 2200, name: "two-column-pages.pdf")
	pdf.restoreGState()
	pdf.endPDFPage()
}
pdf.closePDF()
try writeText(pages.flatMap { $0 }, name: "two-column-pages")
print("Wrote quality fixtures to \(fixturesDir.path)")
