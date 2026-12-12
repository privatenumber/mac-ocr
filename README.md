<p align="center">
	<img src=".github/logo.webp" width="200" alt="mac-ocr logo">
</p>

<h1 align="center">mac-ocr</h1>

<p align="center">
	Copy text from screenshots, read receipts, and make scanned PDFs searchable.
</p>

> [!NOTE]
> `mac-ocr` uses [Apple Vision](https://developer.apple.com/documentation/vision) on your Mac. Once installed, it can read local files offline. No uploads or API keys required.

## CLI usage

The npm package requires Node.js 22+. The bundled binary runs on macOS 10.15+ without Xcode.

Choose one way to read a receipt:

```sh
# Try it once without installing globally
npx mac-ocr receipt.jpg

# Or install globally for regular use
npm install -g mac-ocr
mac-ocr receipt.jpg
```

The boxes highlight the text `mac-ocr` found. The terminal shows the plain text you get back.

![A cafe receipt with each recognized phrase highlighted alongside the terminal output, from PAPER MOON CAFE to $7.75.](.github/receipt.svg)

### Try it without a local file

Run this to read a [sample image](Tests/fixtures/hello.png) straight from its URL. You should see `Hello World`.

```sh
npx mac-ocr https://raw.githubusercontent.com/privatenumber/mac-ocr/v1.2.1/Tests/fixtures/hello.png
```

### Copy an error message from a screenshot

```sh
mac-ocr screenshot.png | pbcopy
```

Paste the text into a search box or bug report.

### Search a scanned document in Preview

```sh
mac-ocr searchable-pdf lease.pdf
open -a Preview lease.ocr.pdf
```

Press Command-F to find a clause, or select text to copy it. The original `lease.pdf` stays intact.

If you photographed each page separately, combine the photos in page order:

```sh
mac-ocr searchable-pdf --merge -o combined.pdf page1.jpg page2.jpg
```

### Read a bilingual invoice

`mac-ocr` detects languages automatically. If it misses text on a scanned Japanese invoice with English product names, specify both languages:

```sh
mac-ocr invoice.pdf -l ja-JP -l en-US
```

> [!TIP]
> Put the main language first. Here, Vision prioritizes Japanese and also looks for English. Run `mac-ocr languages` to see what your Mac supports.

### Find a coffee receipt

Save one text file per photo, then search them all:

```sh
mac-ocr receipts/*.jpg -o text/
grep -il 'coffee' text/*.txt
```

### Copy a table into Markdown

By default, `mac-ocr` reads this table one column at a time. Use `--format markdown` to keep each product on the same row as its quantity and price.

> [!NOTE]
> Markdown output requires macOS 26 or later.

Save the [sample image](Tests/quality/fixtures/table.png) as `table.png` to compare the two commands:

<table>
<tr>
<th>Plain text (first 8 lines)</th>
<th>Markdown (full output)</th>
</tr>
<tr>
<td><code>mac-ocr table.png</code></td>
<td><code>mac-ocr table.png --format markdown</code></td>
</tr>
<tr>
<td valign="top">

```text
Product
Pencils
Folders
Markers
Notebooks
Erasers
Units
12
```

</td>
<td valign="top">

```text
| Product | Units | Price | Amount |
| --- | --- | --- | --- |
| Pencils | 12 | 2.50 | 30.00 |
| Folders | 8 | 4.25 | 34.00 |
| Markers | 6 | 3.75 | 22.50 |
| Notebooks | 15 | 6.20 | 93.00 |
| Erasers | 20 | 1.40 | 28.00 |
```

</td>
</tr>
</table>

See the [CLI reference](docs/CLI.md) for languages, page-by-page JSON, and output options.

## Node.js API

Install with `npm install mac-ocr`, then pass a path or image bytes:

```js
import { ocr } from 'mac-ocr'

console.log(await ocr('receipt.jpg'))
```

### Find the pages that mention a cancellation policy

Check each page as it's recognized, without waiting for the entire contract:

```js
import { streamOcr } from 'mac-ocr'

for await (const page of streamOcr('contract.pdf')) {
    if (page.text.toLowerCase().includes('cancellation')) {
        console.log(`Page ${page.page}`)
    }
}
```

### Save a searchable copy

```js
import { createSearchablePdf } from 'mac-ocr'

await createSearchablePdf('scan.jpg', { output: 'searchable.pdf' })
```

See the [Node.js reference](docs/NODE.md) for word positions, batch processing, and cancellation. [Migrating from v1?](docs/NODE.md#migrating-from-v1)

## Agent skills

The [bundled skill](skills/mac-ocr/SKILL.md) teaches your agent when to use `mac-ocr`, how to extract text page by page, and how to make searchable copies without overwriting files. Choose which agents to install it for in the current project:

```sh
mac-ocr skills -i
```

Try asking: "Find the warranty period in these scanned manuals. Quote the relevant lines and give me the filename and page number."

If your agent already connects to other services, it can use the recognized text in those workflows too. For example:

- **Email to spreadsheet:** "Read the receipts attached to this email and add the date, vendor, and total to my expenses sheet."
- **Scan to calendar:** "Find the renewal deadline in this scanned lease and draft a reminder for two weeks before it's due."

`mac-ocr` handles recognition locally. Your agent handles service access and decides what data to send according to its settings.

See [installation options](docs/CLI.md#skills) for global installs and removal.
