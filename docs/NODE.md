# Node.js API

`mac-ocr` ships a typed ESM API for Node.js 22+ on macOS. It runs the bundled native binary without a native addon. [Migrating from v1?](#migrating-from-v1)

| Task | API | Result |
| --- | --- | --- |
| Read a document | `ocr(input)` | Plain text |
| Preserve headings and tables | `ocr(input, { format: markdown() })` | Markdown on macOS 26+ |
| Locate recognized text | `ocr(input, { format: textRegions() })` | Pages with regions and confidence scores |
| Process a batch incrementally | `streamOcr(inputs)` | Async iterable of pages |
| Make a searchable copy | `createSearchablePdf(input, { output })` | File at `output` |
| Get PDF bytes | `createSearchablePdf(input)` | `Uint8Array` |

## Install and import

```sh
npm install mac-ocr
```

```ts
import { ocr, streamOcr, textRegions, markdown, detectOrientation, createSearchablePdf, supportedLanguages } from 'mac-ocr'
```

## Input

Pass a local path string, a `file:` URL object, or complete image or PDF bytes (`Buffer`, `Uint8Array`, or `ArrayBuffer`). Relative paths resolve against the working directory. Strings are literal filenames, including `-`. Fetch remote files yourself. Keep bytes unchanged until the operation finishes.

## `ocr(input, options?)`

```ts
const text = await ocr('book.pdf')
const chapter = await ocr('book.pdf', { page: 3, format: markdown() })
```

The default result is a string with `\n\n` between pages. `markdown()` uses document layout recognition on macOS 26 or later and also returns a string. It does not support `fast: true` or positive `confidence`.

For locations and confidence scores, reuse a format across calls:

```ts
const format = textRegions({ includeWordBounds: true, alternatives: 2 })
const pages = await ocr('book.pdf', { format })
for (const page of pages) {
  for (const region of page.regions) {
    console.log(region.text, region.confidence, region.bounds, region.words)
  }
}
```

`textRegions()` returns a format that makes `ocr()` resolve to `TextRegionsPage[]`, even for one image. Each region has `text`, `confidence` and `bounds`. Set `includeWordBounds: true` for `words` with `text` and `bounds`. All bounds use `{ x, y, width, height }` normalized to 0 through 1 from the top left. `alternatives` accepts an integer from 0 through 9 and limits the number of additional readings per region (default 0). Each alternative has `text` and `confidence` and excludes the best candidate.

## `detectOrientation(input, options?)`

Pass image bytes (`Uint8Array` or `Buffer`). The result is the clockwise rotation in degrees needed to make the text upright after applying EXIF orientation. For example, a scan displayed 90° clockwise needs a `270` correction.

```ts
const correction = await detectOrientation(bytes, { languages: ['ja-JP', 'en-US'] })
// 0 | 90 | 180 | 270 | null
```

`0` means upright. `null` means Vision recognized no text or the leading directions tied. Each recognized line gets one vote. Detection uses accurate recognition and accepts only `languages` and `signal`. It does not rotate the image or measure small amounts of skew.

## `streamOcr(inputs, options?)`

Pass one document or a synchronous or asynchronous iterable of documents. Each item must be a complete input. A file stream that yields chunks of one PDF is not a document stream.

```ts
import { glob } from 'node:fs/promises'

for await (const page of streamOcr(glob('scans/**/*.{pdf,png}'))) {
  console.log(page.inputIndex, page.page, page.pageCount, page.text)
}
```

Pages arrive in input order with a zero-based `inputIndex`, one-based `page`, original `pageCount`, display-oriented pixel `width` and `height`, and `text`. The same page fields except `inputIndex` appear in collected `TextRegionsPage` results. Pass `format: textRegions()` to include `regions` on streamed pages.

The iterator starts work on demand. It requests the next page only when you advance and finishes the current document before pulling another. `break` closes the worker. An error stops iteration. For large inputs, prefer paths: PDFs open directly from disk, while byte inputs require a whole document and its base64 encoding.

## `createSearchablePdf(input, options?)`

```ts
const bytes = await createSearchablePdf('scan.jpg')
await createSearchablePdf(['cover.png', 'book.pdf'], { output: 'output/book.pdf', overwrite: false })
```

Pass one input or a non-empty array to merge in order. Merging stages byte inputs in temporary files and passes local paths directly. Without `output`, the promise resolves to a complete `Uint8Array`. With a literal output path or `file:` URL object it resolves to `void` after publication.

Paths do not expand templates or infer directory output. The destination must differ from every source, including existing hard links and symlinks. Do not replace paths during processing.

File output replaces an existing file by default. Set `overwrite: false` with `output` to preserve it. If the destination exists at publication, even if another process created it during OCR, the promise rejects with a `MacOcrError` whose `kind` is `runtime` and `code` is `output_exists`.

Missing parent directories are created. Output is finalized and closed in a unique sibling `.<destination-name>.<uuid>.tmp`, then atomically renamed to the destination. Before publication, failures preserve an existing destination. Normal errors clean up the temporary file; process termination can leave it behind. Completion does not guarantee durability across power failure. Debug sidecars follow the same overwrite policy but are published separately after the PDF. A sidecar collision leaves the new PDF in place. A debug sidecar that aliases the input is rejected by native validation.

File output avoids retaining the complete encoded output PDF in an application-owned memory buffer. Local PDFs open through a file-backed Core Graphics document. An unchanged, fully searchable PDF is copied byte-for-byte, preserving its metadata; rewritten PDFs have the [same preservation limitations as the CLI](CLI.md#searchable-pdf), including loss of annotations, outlines, and metadata. Page plans/references, rendering, Vision, and framework caches still consume memory. This is not constant memory, bounded total RSS, or zero-copy operation. The bytes API and CLI stdout still buffer output; stdin and URL inputs are not streamed.

A pre-aborted call rejects before starting output work. An active abort terminates the native child and rejects with `MacOcrError` kind `abort` after child closure. Cancellation before publication preserves the previous destination; cancellation racing with the final rename can leave a complete new destination. There is no rollback after publication. Distinct input files remain untouched.

## `supportedLanguages(options?)`

Lists the recognition languages Vision supports on this macOS version (BCP-47 codes). They apply to OCR and both searchable-PDF overloads. Returns `Promise<string[]>`.

```ts
const languages = await supportedLanguages()              // accurate recognizer
const fastLanguages = await supportedLanguages({ fast: true })
```

## Options

`ocr`, `streamOcr`, and both `createSearchablePdf` overloads share these (all optional):

| Option | Type | Effect |
|---|---|---|
| `fast` | `boolean` | Use the faster character-by-character recognizer instead of the default neural net — lower accuracy; see [Recognition levels](CLI.md#recognition-levels) |
| `languages` | `string[]` | Recognition languages (BCP-47). Order matters: for a mostly Japanese form with some English, try `['ja-JP', 'en-US']`. Explicit languages can recover text that automatic detection misses. Codes outside `supportedLanguages()` cause a `usage` error. |
| `confidence` | `number` | Drop observations below this confidence (`0`–`1`) |
| `customWords` | `string[]` | Custom vocabulary to bias recognition toward |
| `languageCorrection` | `boolean` | Language correction (default `true`) |
| `minTextHeight` | `number` | Ignore text shorter than this fraction of image height (`0`–`1`) |
| `regionOfInterest` | object \| tuple \| string | Restrict recognition to a sub-rectangle (see below) |
| `pdfDpi` | `number \| 'auto'` | PDF rasterization DPI (`'auto'` default, or `72`–`600`) |
| `password` | `string` | Password for an encrypted PDF (falls back to `MAC_OCR_PDF_PASSWORD`). Never included in process arguments (`argv`) |
| `signal` | `AbortSignal` | Abort this operation |

`ocr` and `streamOcr` additionally accept:

| Option | Type | Effect |
|---|---|---|
| `page` | `number` | Select one page per input, starting at 1. An out-of-range page fails the operation. |
| `format` | `MarkdownFormat` \| `TextRegionsFormat` | Use `markdown()` or `textRegions()` instead of plain text. |

Both `createSearchablePdf` overloads additionally accept:

| Option | Type | Effect |
|---|---|---|
| `ocrAllPages` | `boolean` | OCR every page, including pages that already have selectable text (skipped by default). For hybrid scan-plus-stamp pages; existing digital text may appear twice in copy/search |
| `ocrStrategy` | `'auto' \| 'standard' \| 'partitioned'` | Searchable PDF OCR strategy. Default `auto`; use `standard` to force full-page OCR only, or `partitioned` to force the recursive partitioned pass for eligible pages |
| `imageQuality` | `number` | Visible image layer quality for image inputs (`0`–`1`). OCR still uses the original full-resolution image; PDF inputs are not recompressed |
| `imagePageDpi` | `number` | DPI to use for image input page sizing. OCR still uses the original full-resolution image; PDF inputs are not affected |
| `imageDownsampleDpi` | `number` | Maximum DPI for the visible image layer of image inputs. OCR and page size are not affected; PDF inputs are not downsampled |

`supportedLanguages` accepts only `{ fast?: boolean }`.

### `regionOfInterest`

Normalized, top-left origin. Three accepted forms:

```ts
{ x: 0, y: 0, width: 1, height: 0.5 }   // object
[0, 0, 1, 0.5]                          // tuple: [x, y, width, height]
'0,0,1,0.5'                             // string
```

Object and tuple forms are validated by Node before OCR begins. Invalid values throw `RangeError` or `TypeError`.

## Migrating from v1

- Use `await ocr(input)` instead of `(await ocr(input)).text`. Multi-page PDFs are accepted.
- For structured results, use `await ocr(input, { format: textRegions() })`. This returns an array of `TextRegionsPage` objects even for one image. Use `TextRegionsPage` instead of `OcrResult` and `TextRegion` instead of `Observation`. Read `regions` and `bounds` instead of `observations` and `boundingBox`. Regions no longer expose `requestRevision`.
- Replace `ocr.pages(input)` with `streamOcr(input)`. Call it again for each pass. Instead of `OcrPages`, use `AsyncIterable<StreamPage>` for text or `AsyncIterable<StreamPage & TextRegionsPage>` with `format: textRegions()`.
- Replace `maxCandidates: n` with `format: textRegions({ alternatives: n - 1 })`. Read the best result from `region.text` and `region.confidence`. Unlike `candidates`, `region.alternatives` excludes the best result.
- Use `Bytes` for byte-only parameters. `Input` now also accepts local paths and `file:` URLs.
- Replace `createSearchablePdf({ inputPath, outputPath })` with `createSearchablePdf(inputPath, { output: outputPath })`.

## Errors

Native failures throw `MacOcrError`. Node input validation and filesystem checks can throw standard JavaScript or system errors.

```ts
import { MacOcrError } from 'mac-ocr'

try {
  await ocr(bytes)
} catch (error) {
  if (error instanceof MacOcrError) {
    error.kind      // category — see below
    error.code      // machine-readable error code, when available
    error.exitCode  // process exit code, or null (signal/never-started)
    error.stderr    // captured CLI stderr
  }
}
```

| `kind` | When |
|---|---|
| `usage` | Invalid native options or page selection |
| `unavailable` | A feature isn't available on this macOS version |
| `runtime` | Recognition or I/O failure, queue capacity exceeded (`code: 'queue_capacity_exceeded'`), or the binary was killed by a signal that wasn't your `AbortSignal` |
| `internal` | An unexpected CLI failure |
| `abort` | Cancelled via your `AbortSignal` — never anything else |
| `spawn` | The binary couldn't be started |
| `parse` | Invalid service response or unexpected page sequence |

## Cancellation

```ts
const controller = new AbortController()
setTimeout(() => controller.abort(), 5_000)
await ocr(bytes, { signal: controller.signal })   // rejects with MacOcrError, kind 'abort'
```

Queued `ocr()` calls stop waiting immediately when aborted. Aborting active recognition stops its worker. If your async input producer is waiting for I/O, pass the same signal to that I/O so it can stop too. Aborted calls reject with `MacOcrError` kind `abort`.

## Concurrency

Each module instance has independent limits:

- `ocr()` and `detectOrientation()` share a queue and run up to four calls in parallel between them. Workers start on demand, accept more calls as they finish, and exit after 30 seconds of inactivity. Idle workers let Node exit.
- `streamOcr()` uses a dedicated worker from the first document until the stream ends. Up to four streams can hold workers, even when paused. A fifth stream rejects instead of waiting. Finish, close, or abort a stream to free its worker. Paused streams leave `ocr()` available.
- `createSearchablePdf()` runs up to two calls in parallel, each in its own process.
- `supportedLanguages()` shares concurrent queries with the same `fast` setting. A later call starts a new query.

The shared recognition queue and the separate `createSearchablePdf()` queue each accept up to 1,024 waiting calls and 64 MiB of waiting inputs in first-in, first-out order. Paths count by UTF-8 length. Each byte view counts its entire backing buffer. These limits exclude active calls and results.

Calls that exceed either queue limit or the stream limit reject with `MacOcrError` code `queue_capacity_exceeded`. For large batches, limit the number of calls in flight and pass file paths when possible.

If no recognition worker can start, queued recognition calls reject with `kind: 'spawn'`. A later call can retry. If another worker is running, queued calls keep their place.

On Apple Silicon, macOS may need to compile recognition models on first use. Starting several workers at once can repeat that work. If your first batch is slow, try awaiting `ocr()` for one small image with text representative of the batch before submitting the rest. Use the same languages and recognition settings. A blank image or a call with `fast: true` can leave the default recognizer cold.

## Runtime behavior

Recognition sends passwords through the service's stdin. Searchable PDF creation uses `MAC_OCR_PDF_PASSWORD`.

## Tree-shaking

The package is side-effect free (`"sideEffects": false`), so a bundler's dead-code elimination keeps only what you import — e.g. importing just `supportedLanguages` won't retain the OCR or searchable-PDF code.

See the [CLI reference](./CLI.md) for the underlying command behavior, output schema, and coordinate system.
