import CoreGraphics
import Foundation
import ImageIO

extension SearchablePDF {
	struct ImagePage {
		let image: CGImage
		let mediaBox: CGRect
		let visiblePDFData: Data
		let visiblePDFDocument: CGPDFDocument
		let visiblePDFPage: CGPDFPage
	}

	static func validateImageQuality(_ value: Double?) throws {
		guard let value else { return }
		guard value.isFinite, value >= 0, value <= 1 else {
			throw MessageError("--image-quality must be between 0.0 and 1.0")
		}
	}

	static func validateImageDPI(_ value: Double?, name: String) throws {
		guard let value else { return }
		guard value.isFinite, value >= 36, value <= 2400 else {
			throw MessageError("\(name) must be between 36 and 2400")
		}
	}

	static func imagePage(
		from source: CGImageSource,
		label: String,
		config: RenderConfig
	) throws -> ImagePage {
		guard let image = uprightImage(from: source) else {
			throw MessageError("Cannot read image from \(label)")
		}
		let mediaBox = imageMediaBox(source: source, image: image, imagePageDpi: config.imagePageDpi)
		let downsampled = downsampleVisibleImage(
			image,
			mediaBox: mediaBox,
			imageDownsampleDpi: config.imageDownsampleDpi
		)
		let visibleImage = config.imageQuality == nil ? downsampled : flattenOverWhite(downsampled)
		let data = try makeVisibleImagePDF(image: visibleImage, imageQuality: config.imageQuality)
		guard let provider = CGDataProvider(data: data as CFData),
			let document = CGPDFDocument(provider),
			let page = document.page(at: 1)
		else {
			throw MessageError("Could not create PDF image layer for \(label)")
		}
		return ImagePage(
			image: image,
			mediaBox: mediaBox,
			visiblePDFData: data,
			visiblePDFDocument: document,
			visiblePDFPage: page
		)
	}

	static func displayBox(for page: CGPDFPage) -> CGRect {
		let cropBox = page.getBoxRect(.cropBox)
		// Widen to Int before abs: abs(Int32.min) traps on a hostile /Rotate.
		let rotated = abs(Int(page.rotationAngle)) % 180 == 90
		return CGRect(
			x: 0,
			y: 0,
			width: rotated ? cropBox.height : cropBox.width,
			height: rotated ? cropBox.width : cropBox.height
		)
	}

	private static func imageMediaBox(source: CGImageSource, image: CGImage, imagePageDpi: Double?) -> CGRect {
		if let imagePageDpi {
			return CGRect(
				x: 0,
				y: 0,
				width: CGFloat(image.width) / CGFloat(imagePageDpi) * 72,
				height: CGFloat(image.height) / CGFloat(imagePageDpi) * 72
			)
		}

		let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
		let rawWidth = dpiValue(properties?[kCGImagePropertyDPIWidth])
		let rawHeight = dpiValue(properties?[kCGImagePropertyDPIHeight])
		let swapsAxes = orientationSwapsAxes(readOrientation(from: source))
		let dpiWidth = normalizedDPI(swapsAxes ? rawHeight : rawWidth)
		let dpiHeight = normalizedDPI(swapsAxes ? rawWidth : rawHeight)

		return CGRect(
			x: 0,
			y: 0,
			width: CGFloat(image.width) / CGFloat(dpiWidth) * 72,
			height: CGFloat(image.height) / CGFloat(dpiHeight) * 72
		)
	}

	private static func dpiValue(_ value: Any?) -> Double? {
		switch value {
		case let value as Double:
			return value
		case let value as Float:
			return Double(value)
		case let value as Int:
			return Double(value)
		case let value as NSNumber:
			return value.doubleValue
		default:
			return nil
		}
	}

	private static func normalizedDPI(_ value: Double?) -> Double {
		guard let value, value.isFinite, value >= 36, value <= 2400 else {
			return 72
		}
		return value
	}

	private static func orientationSwapsAxes(_ orientation: CGImagePropertyOrientation) -> Bool {
		switch orientation {
		case .left, .leftMirrored, .right, .rightMirrored:
			return true
		default:
			return false
		}
	}

	private static func downsampleVisibleImage(
		_ image: CGImage,
		mediaBox: CGRect,
		imageDownsampleDpi: Double?
	) -> CGImage {
		guard let imageDownsampleDpi else { return image }
		let targetWidth = min(
			image.width,
			Int((mediaBox.width / 72 * CGFloat(imageDownsampleDpi)).rounded(.up))
		)
		let targetHeight = min(
			image.height,
			Int((mediaBox.height / 72 * CGFloat(imageDownsampleDpi)).rounded(.up))
		)
		guard targetWidth > 0, targetHeight > 0,
			targetWidth < image.width || targetHeight < image.height
		else {
			return image
		}

		guard
			let context = CGContext(
				data: nil,
				width: targetWidth,
				height: targetHeight,
				bitsPerComponent: 8,
				bytesPerRow: 0,
				space: CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
			)
		else {
			return image
		}
		let rect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
		context.interpolationQuality = .high
		context.clear(rect)
		context.draw(image, in: rect)
		return context.makeImage() ?? image
	}

	private static func makeVisibleImagePDF(image: CGImage, imageQuality: Double?) throws -> Data {
		let data = NSMutableData()
		guard
			let destination = CGImageDestinationCreateWithData(
				data as CFMutableData,
				"com.adobe.pdf" as CFString,
				1,
				nil
			)
		else {
			throw MessageError("Could not create PDF image destination")
		}

		let properties: [CFString: Any] = [
			kCGImagePropertyDPIWidth: 72,
			kCGImagePropertyDPIHeight: 72,
		]
		if let imageQuality {
			let jpegData = try encodeJPEG(image: image, quality: imageQuality)
			guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
				throw MessageError("Could not read compressed image layer")
			}
			CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
		} else {
			CGImageDestinationAddImage(destination, image, properties as CFDictionary)
		}
		guard CGImageDestinationFinalize(destination) else {
			throw MessageError("Could not encode PDF image layer")
		}
		return data as Data
	}

	private static func encodeJPEG(image: CGImage, quality: Double) throws -> Data {
		let data = NSMutableData()
		guard
			let destination = CGImageDestinationCreateWithData(
				data as CFMutableData,
				"public.jpeg" as CFString,
				1,
				nil
			)
		else {
			throw MessageError("Could not create compressed image destination")
		}
		let properties: [CFString: Any] = [
			kCGImageDestinationLossyCompressionQuality: quality,
			kCGImagePropertyDPIWidth: 72,
			kCGImagePropertyDPIHeight: 72,
		]
		CGImageDestinationAddImage(destination, image, properties as CFDictionary)
		guard CGImageDestinationFinalize(destination) else {
			throw MessageError("Could not encode compressed image layer")
		}
		return data as Data
	}

	private static func flattenOverWhite(_ image: CGImage) -> CGImage {
		guard image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst else {
			return image
		}
		guard
			let context = CGContext(
				data: nil,
				width: image.width,
				height: image.height,
				bitsPerComponent: 8,
				bytesPerRow: 0,
				space: CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
			)
		else {
			return image
		}
		let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
		context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
		context.fill(rect)
		context.draw(image, in: rect)
		return context.makeImage() ?? image
	}

	/// Decode a full-resolution, EXIF-orientation-corrected (upright) image.
	/// ImageIO applies the orientation transform when
	/// `kCGImageSourceCreateThumbnailWithTransform` is set, so we never have to
	/// hand-roll the 8-case orientation matrix.
	private static func uprightImage(from source: CGImageSource) -> CGImage? {
		let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
		let pixelWidth = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
		let pixelHeight = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
		let maxDimension = max(pixelWidth, pixelHeight)
		guard maxDimension > 0 else {
			return CGImageSourceCreateImageAtIndex(source, 0, nil)
		}
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceThumbnailMaxPixelSize: maxDimension,
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
			?? CGImageSourceCreateImageAtIndex(source, 0, nil)
	}
}
