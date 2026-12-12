/** Image or PDF bytes. Keep them unchanged until the consuming operation finishes. */
export type Bytes = Uint8Array | ArrayBuffer;
export type Input = string | URL | Bytes;
export type Inputs = Input | Iterable<Input> | AsyncIterable<Input>;

/** Normalized 0–1 rectangle, top-left origin. */
export type BoundingBox = {
	x: number;
	y: number;
	width: number;
	height: number;
};

export type TextCandidate = {
	text: string;
	confidence: number;
};

export type TextRegion = TextCandidate & {
	bounds: BoundingBox;
	alternatives?: TextCandidate[];
	words?: {
		text: string;
		bounds: BoundingBox;
	}[];
};

/** OCR result for a single image or PDF page. */
export type OcrPage = {

	/** 1-based page index (always 1 for images). */
	page: number;

	/** Total page count (always 1 for images). */
	pageCount: number;

	/** Display-oriented pixel width (honors EXIF orientation). */
	width: number;

	/** Display-oriented pixel height. */
	height: number;

	/** Every observation's text joined by newlines. */
	text: string;
};

export type TextRegionsPage = OcrPage & { regions: TextRegion[] };
export type StreamPage = OcrPage & { inputIndex: number };
export type TextRegionsFormat = {
	readonly type: 'textRegions';
	readonly includeWordBounds?: boolean;
	readonly alternatives?: number;
};
export type MarkdownFormat = { readonly type: 'markdown' };

/**
 * Region of interest in normalized top-left-origin coordinates. Accepts an
 * object `{ x, y, width, height }`, a tuple `[x, y, width, height]`, or a
 * `"x,y,width,height"` string. Structured forms are validated by Node before OCR begins.
 */
export type RegionOfInterest =
	| BoundingBox
	| readonly [x: number, y: number, width: number, height: number]
	| string;

/** Options shared by `ocr` and `createSearchablePdf`. */
export type CommonOptions = {

	/** Use fast recognition (lower accuracy, much faster). */
	fast?: boolean;

	/** Recognition languages (BCP-47, e.g. `['en-US', 'ja-JP']`). */
	languages?: string[];

	/** Drop observations below this confidence (0–1). */
	confidence?: number;

	/** Custom vocabulary words to bias recognition toward. */
	customWords?: string[];

	/** Language correction. Default `true`; set `false` to disable. */
	languageCorrection?: boolean;

	/** Ignore text shorter than this fraction of image height (0–1). */
	minTextHeight?: number;

	/** Restrict recognition to a sub-rectangle of the image. */
	regionOfInterest?: RegionOfInterest;

	/** PDF rasterization DPI. `'auto'` (default) or an integer 72–600. */
	pdfDpi?: number | 'auto';

	/** Password for an encrypted PDF (falls back to `MAC_OCR_PDF_PASSWORD`). */
	password?: string;

	/** Abort this operation. */
	signal?: AbortSignal;
};

export type OcrOptions = CommonOptions & {

	/** Select one 1-based page per input. Defaults to all pages. */
	page?: number;
	format?: MarkdownFormat | TextRegionsFormat;
};

/**
 * Recognition/PDF options for both {@link createSearchablePdf} overloads.
 * File calls wait for child closure on abort; publication can win an abort race.
 */
export type SearchablePdfOptions = CommonOptions & ({

	/** Write to a literal local path instead of returning PDF bytes. */
	output: string | URL;

	/** Set to false to reject with `output_exists` instead of replacing a file. Default true. */
	overwrite?: boolean;
} | {
	output?: string | URL;
	overwrite?: undefined;
}) & {

	/**
	 * OCR every page, including pages that already have selectable text
	 * (skipped by default). Use for hybrid pages — a scan plus a small digital
	 * stamp or page number — at the cost of existing digital text appearing
	 * twice in copy/search.
	 */
	ocrAllPages?: boolean;

	/**
	 * Visible image layer quality for image inputs (`0`–`1`). OCR still uses the
	 * original full-resolution image. PDF inputs are not recompressed.
	 */
	imageQuality?: number;

	/**
	 * DPI to use for image input page sizing. OCR still uses the original
	 * full-resolution image. PDF inputs are not affected.
	 */
	imagePageDpi?: number;

	/**
	 * Maximum DPI for the visible image layer of image inputs. OCR and page size
	 * are not affected. PDF inputs are not downsampled.
	 */
	imageDownsampleDpi?: number;

	/** OCR strategy for searchable PDFs. Default `'auto'`. */
	ocrStrategy?: 'auto' | 'standard' | 'partitioned';
};
