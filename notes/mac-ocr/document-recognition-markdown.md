# Structured Document Recognition (`--format markdown`)

## Decision

Expose macOS 26+ [`RecognizeDocumentsRequest`](https://developer.apple.com/documentation/vision/recognizedocumentsrequest) through `--format markdown` (`-f md`) on `mac-ocr`, rendering titles, paragraphs, lists, and GitHub-Flavored Markdown tables in Vision's reading order. Keep `text`, `json`, and `jsonl` on [`VNRecognizeTextRequest`](https://developer.apple.com/documentation/vision/vnrecognizetextrequest).

## Why we investigated this

An earlier branch (`#19`, `staging`) added a separate `mac-ocr document` subcommand and `ocrDocument()` Node API on top of `RecognizeDocumentsRequest`. Before porting it to `master`, we tested two questions from first principles on macOS 27.0.1 (arm64):

1. Does `RecognizeDocumentsRequest` improve raw text recall on dense forms (such as IRS Form 1040 or Japanese tax forms)?
2. Should it be a separate subcommand, a `--structured` flag, an automatic backend under `--format text`, or `--format markdown`?

## Experiments

### 1. Accuracy and structure vs `VNRecognizeTextRequest` (6 quality fixtures)

| Fixture | `VNRecognizeTextRequest` | `RecognizeDocumentsRequest` (default `minH=0.03125`) | `RecognizeDocumentsRequest` (`minH=0.001`) | Structure detected |
| --- | --- | --- | --- | --- |
| `table.png` (`1700x1100`) | recall 95.8%, CER 0.691, orderErr 0.328 | **recall 100.0%, CER 0.000, orderErr 0.000** | recall 95.8% (drops isolated `8` cell) | `6x4` table, 24 paragraphs |
| `two-column-pages.pdf` | recall 98.9%, CER 0.005, orderErr 0.000 | **recall 100.0%, CER 0.000, orderErr 0.000** | — | 13 paragraphs |
| `federal-register.jpg` (`1700x2200`) | recall 96.0%, CER 0.042, orderErr 0.000 | recall 95.4%, CER 0.049, orderErr 0.000 | — | 75 paragraphs, 0 tables |
| `irs-form-1040.jpg` (`1700x2200`) | recall 94.9%, CER 0.283 | recall **80.3%** (-14.6pp) | recall **94.6%**, CER **0.283** | `8x9` table, 184 paragraphs, 2 lists |
| `japanese-tax-form.jpg` (`2480x1753`) | recall 46.5%, CER 0.753 | recall **39.4%** (-7.1pp) | recall **47.0%** (+0.5pp) | 0 tables, 120–149 paragraphs, 1 list |
| `small-text-large-page.png` (`2550x3300`) | recall 31.0%, CER 0.708 | recall **0.0%** (blank) | recall **29.6%** | 0 tables, 0–9 paragraphs |

Findings:
- `RecognizeDocumentsRequest` shares the same underlying text-recognition downscaling ceiling as `VNRecognizeTextRequest`. It does not rescue tiny glyphs on dense Japanese or small-text forms (tiling/partitioning is what solves that: `japanese-tax-form.jpg` jumped from 46.5% to 75.4% at `3x2`).
- Apple's default `minimumTextHeightFraction` (`1/32 = 0.03125`) trades small-text recall on dense scans for cleaner table detection: lowering it to `0.001` improved word recall on `irs-form-1040.jpg` (80.3% -> 94.6%), but also caused Vision to drop the `8x9` table on `irs-form-1040.jpg` and drop the isolated `8` cell on `table.png`. We therefore keep Apple's default unless the caller explicitly passes `--min-text-height`.
- Where `RecognizeDocumentsRequest` excels is layout structure and reading order: on `table.png`, `VNRecognizeTextRequest` scrambled cells column-by-column (`0.691` CER) and missed `8`, while `RecognizeDocumentsRequest` returned a clean `6x4` table at `0.000` CER.

### 2. Warm alternating latency (median of 3 runs, `minH=0.001`)

| Image | `VNRecognizeTextRequest` | `RecognizeDocumentsRequest` | Ratio |
| --- | ---: | ---: | ---: |
| `hello.png` | 25.9 ms | 29.7 ms | 1.15x |
| `document-photo.png` | 88.3 ms | 81.2 ms | 0.92x |
| `table.png` | 91.2 ms | 121.0 ms | 1.33x |
| `federal-register.jpg` | 422.0 ms | 594.5 ms | 1.41x |
| `irs-form-1040.jpg` | 429.8 ms | 495.4 ms | 1.15x |
| `japanese-tax-form.jpg` | 1250.9 ms | 1292.4 ms | 1.03x |

Warm overhead is modest (`0.92x` to `1.41x`), though the very first call on a cold system loads Apple's document layout model (observed 20–40s once).

### 3. Multiple embedded and scattered tables

| Synthetic layout | Canvas & font | Tables detected | Other blocks |
| --- | --- | --- | --- |
| Report with 3 vertical tables between prose | `1400x2200`, 24pt | **3 / 3** (`4x4, 4x4, 4x4`) | 49 paragraphs |
| 4 scattered tables (2x2 staggered) | `1600x1200`, 22pt | **4 / 4** (`4x3, 4x3, 4x3, 4x3`) | 43 paragraphs |
| 10 tiny scattered tables + prose + list | `2400x2000`, 16pt | **0 / 10** | 90 paragraphs, 1 list |

`RecognizeDocumentsRequest` handles multiple tables embedded in prose or scattered across a page, subject to the same minimum glyph-size floor.

## Alternatives considered

1. **Separate `mac-ocr document` subcommand (`#19`)**: Rejected. Unlike `searchable-pdf` (which writes a PDF artifact), layout recognition takes the same inputs and produces text output; a separate subcommand duplicates CLI routing and forces users to treat documents with embedded tables as a separate tool.
2. **`--structured` flag**: Rejected. The name implies the entire image is one structured object, which is misleading when a receipt or report contains prose plus one or more tables.
3. **Automatic under `--format text` on macOS 26+ (when `--fast` is off)**: Rejected for three reasons:
   - `document.text.transcript` still prints table cells one per line rather than formatted tables unless rendered as Markdown.
   - `mac-ocr file.png` (`text`) and `mac-ocr file.png --format json` (`.text`) would use different engines and return different text on the same machine.
   - Default `mac-ocr` runs would pay the first-run document model cold load and change behavior silently across macOS 15 vs macOS 26+.
4. **`--format markdown` (`-f md`)**: Chosen. Explicit opt-in, keeps `text`/`json`/`jsonl` consistent across macOS 12–27, has a clear reason to require macOS 26+ and reject `--fast`, and renders titles, paragraphs, lists, and GFM tables cleanly in visual reading order.
