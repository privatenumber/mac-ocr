---
name: mac-ocr
description: Extracting text from images, screenshots, or PDFs on macOS, making scans searchable, or using the mac-ocr CLI or Node.js API. Not for editing existing PDF text.
---

# mac-ocr

Run OCR locally on macOS. If `mac-ocr` isn't on PATH, use `npx mac-ocr` with Node.js 22+.

## Extract text

```sh
mac-ocr screenshot.png
mac-ocr receipts/*.jpg -o text/
mac-ocr scan.pdf --format jsonl
mac-ocr report.pdf --format markdown -o report.md
```

- Use plain text by default. For positions and confidence, use JSONL (one object per page). `--format json` buffers the whole array.
- Markdown needs macOS 26+. Omit `--fast` and confidence filtering.
- Check `mac-ocr languages` before setting languages, e.g. `-l ja-JP -l en-US`. For `--fast`, check `mac-ocr languages --fast`.
- For encrypted PDFs, pass `MAC_OCR_PDF_PASSWORD` through the environment rather than putting a password in command arguments.
- Exit `0` can mean no text. Check stdout. Exit `1` can mean partial batch failure; inspect stderr. For invalid options (`64`), check `mac-ocr --help`.

## Make a searchable copy

```sh
mac-ocr searchable-pdf scan.pdf --no-overwrite
mac-ocr searchable-pdf --merge -o combined.pdf --no-overwrite page1.jpg page2.jpg
```

- The first command writes `scan.ocr.pdf`. Keep the source: rewriting a PDF can discard forms, links, bookmarks, and metadata. Without `--no-overwrite`, existing destinations are replaced.
- `--merge` follows argument order. Use files or URLs, not stdin. For a large PDF, write to a path because stdout buffers the PDF.
- If a digital stamp or page number causes a scanned page to be skipped, retry with `--ocr-all-pages` and a new destination. Existing text may appear twice.

## Integrate with Node.js

Use `ocr(path)` for a string, `ocr(path, { format: textRegions() })` for regions, `streamOcr([path])` for pages, or `createSearchablePdf(path, { output })` for file output. Fetch remote inputs yourself.

Check the [Node.js reference](https://github.com/privatenumber/mac-ocr/blob/master/docs/NODE.md) for option types and cancellation, or the [CLI reference](https://github.com/privatenumber/mac-ocr/blob/master/docs/CLI.md) for schemas and coordinates.

## Report problems

For bugs, stale instructions, or missing features, check the latest release and [existing issues](https://github.com/privatenumber/mac-ocr/issues). File a new issue if authorized, otherwise draft it for approval. Include a minimal synthetic example, actual and expected results, and any suggested fix as an option. Omit private data.
