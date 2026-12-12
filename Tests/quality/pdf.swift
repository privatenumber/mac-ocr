import PDFKit

let arguments = CommandLine.arguments
guard let document = PDFDocument(url: URL(fileURLWithPath: arguments[1])) else {
	fatalError("Cannot open \(arguments[1])")
}

if arguments.count == 3 {
	// Native text would bypass OCR or appear alongside the generated layer.
	let scan = PDFDocument()
	for index in 0..<document.pageCount {
		guard let page = document.page(at: index) else { fatalError("Missing page \(index)") }
		let size = page.bounds(for: .mediaBox).size
		let image = page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .mediaBox)
		guard let raster = PDFPage(image: image) else { fatalError("Cannot rasterize page \(index)") }
		scan.insert(raster, at: index)
	}
	guard scan.write(to: URL(fileURLWithPath: arguments[2])) else { fatalError("Cannot write scan") }
} else {
	print(document.string ?? "")
}
