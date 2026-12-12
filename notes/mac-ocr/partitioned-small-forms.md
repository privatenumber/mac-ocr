# Extra OCR passes on dense forms

Keep the current [partition limits](../../Sources/MacOcrCore/SearchablePDF/PartitionedOCR.swift). On the 2480 x 1753 Japanese tax form, an extra split recovered more words but added enough incorrect or repeated text to make the searchable PDF less accurate.

## Forced partitioning

On 2026-12-13, macOS 27.0.1 on arm64, the release builds produced the following results. The baseline used revision `076fd290702c232d937deac761cb77e52dc99b70`. The experiment allowed one more split in `shouldSplitPartition` for nonempty depth-one crops in explicit `partitioned` mode on pages from 4 to under 8 MP. It kept the existing text-height tests and merged observations from all depths.

| Split | Vision calls | Accepted observations | Word recall | Word precision | Character error rate | Elapsed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Halves | 3 | 371 | 66.42% | 68.59% | 84.50% | 4.17 s |
| Halves and quarters | 7 | 574 | 78.13% | 56.33% | 96.53% | 6.87 s |

Times are single sequential runs. Run each binary under the name `mac-ocr`, with a separate output path per build:

```sh
time MAC_OCR_DEBUG=1 bin/mac-ocr searchable-pdf --ocr-strategy partitioned -o result.pdf Tests/quality/fixtures/japanese-tax-form.jpg
swift Tests/quality/pdf.swift result.pdf > result.txt
```

Compare the PDFKit text with [the transcript](../../Tests/quality/fixtures/japanese-tax-form.txt) using [the quality metrics](../../Tests/quality/metrics.ts): `wordRecall(text, transcript)`, `wordRecall(transcript, text)` for precision, and `characterErrorRate(text, transcript)`. Count `accepted` observations in the debug sidecar. Automatic mode skips this split, so the default corpus comparison cannot catch this regression.

Neither output contained identical accepted strings whose boxes overlapped by at least half the smaller area. That check misses conflicting readings and partial repetitions. In a replay of the debug observations, keeping deeper crops first and discarding boxes with intersection over union of at least 0.5 yielded 65.6% recall and 69.2% precision. The replay excluded short and internal-edge rejections and suppressed contained strings at 60% overlap of the smaller box. It scored joined observations before PDF layout, so it only screens ideas.

Revisit this decision when a way to select readings across scales improves extracted recall without reducing precision or increasing character error. Check additional dense forms and English controls before changing automatic mode.

## Recognizing each region once

Six enlarged crops improved all three PDFKit metrics on the Japanese spread. The same cuts on a single English form nearly doubled character error. Keep this as an experiment for two-page spreads. A midpoint cut can cross a line of text on a single page, and PDFKit reading order also affects character error.

| Fixture and language | Strategy | Word recall | Word precision | Character error rate |
| --- | --- | ---: | ---: | ---: |
| Japanese tax form, `ja-JP` | Partitioned | 63.90% | 79.32% | 83.26% |
| Japanese tax form, `ja-JP` | Six enlarged crops | 66.46% | 83.35% | 77.45% |
| IRS 1040, `en-US` | Partitioned | 95.32% | 88.21% | 33.72% |
| IRS 1040, `en-US` | Six enlarged crops | 94.34% | 93.72% | 65.87% |

These are paired release runs at `4062092` on the same machine as above. The Japanese CLI calls took 7.80 and 10.51 seconds respectively, excluding crop preparation and reassembly. These single runs do not establish a latency budget. Repeated Japanese runs gave the same word scores but different character error rates (83.48% and 78.40% in the earlier runs).

To reproduce with the [quality fixtures](../../Tests/quality/fixtures):

1. Run the partitioned command above with the indicated `-l` language. For the alternative, split the JPEG at its horizontal midpoint into left and right pages. Within each half, count grayscale pixels below 175 per row. At each third of the height, choose the row within 60 pixels that minimizes the ink count across five centered rows plus the distance from the nominal cut.
2. Enlarge each nonoverlapping crop 2x with OpenCV bicubic interpolation. Save as PNG. Run `searchable-pdf --merge --ocr-strategy standard` with the same language, left column first, top to bottom.
3. Place each PDF page back at its original crop rectangle on one page with PyMuPDF `show_pdf_page`, using half a point per original pixel. Extract with PDFKit and score as above. This tests a reconstructed PDF, not the native writer with remapped observations. Scoring separate pages instead changed character error for unenlarged crops from 78.86% to 76.71%.

### Did recognition improve at the right locations?

Compare accepted observations against `pdftotext -bbox` from both spreads of [NTA O9](https://www.nta.go.jp/taxes/shiraberu/shinkoku/tebiki/2025/pdf/O/O9.pdf). Use the fixture for the first spread and `pdftocairo -f 2 -singlefile -scale-to 2480 -jpeg -jpegopt quality=90` for the second. Map boxes back to the original raster. Within each native word or observation, normalize with NFKC, remove whitespace and count overlapping four-character sequences in Japanese runs. Greedily match each sequence once to identical reference text in an intersecting box.

| Spread | Reference sequences | Partitioned matches | Six crops | Six crops at 2x | Fixed thirds at 2x |
| --- | ---: | ---: | ---: | ---: | ---: |
| First | 1,454 | 982 | 1,022 | 1,062 | 911 |
| Second | 2,454 | 817 | 842 | 855 | 845 |

Mirroring the OCR boxes horizontally still gave 75 and 40 matches for enlarged crops. Repeated text and loose intersections can produce misleading hits. Adding 70 pixels of context and retaining observations centered inside each original crop gave 1,056 and 852 matches, so padding did not improve recovery.

Four-character sequences miss short labels. For native runs of two or three kanji at most 18 pixels high, count a hit when the OCR box covers the run's center and contains its text. Enlarged crops improved the first spread from 6 to 17 of 89 runs, but the second stayed at 25 of 160. Native runs can be fragments of a label. Verify complete labels and search highlights on unrelated forms before selecting a strategy.

### Does a detected gutter predict better PDF search?

No. The detector selected four spreads from the same guide and skipped the IRS form, Federal Register, table and small-text raster fixtures. On the second O9 spread, even cuts that avoided character shapes lost 11 baseline search hits and gained only four. Keep the existing strategy.

Each pair below counts correctly located PDFKit hits for short / longer queries. The denominator counts native word occurrences, not distinct strings or manually verified labels.

| Spread | Queries | Partitioned | Midpoint + low ink | Gutter only | Gutter + low ink | Gutter + shape avoidance |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| O9 page 1 | 89 / 131 | 5 / 44 | 16 / 62 | 11 / 49 | 9 / 57 | 11 / 62 |
| O9 page 2 | 160 / 220 | 26 / 42 | 24 / 45 | 25 / 41 | 21 / 42 | 21 / 40 |
| O8 page 1 | 42 / 110 | 12 / 45 | 10 / 45 | 11 / 45 | 11 / 46 | 12 / 48 |
| O10 page 1 | 0 / 23 | 0 / 19 | 0 / 16 | 0 / 16 | 0 / 18 | 0 / 19 |

On O9 page 2, the native boxes for `配偶者の合計所得金額`, `専従者給与` and `青色申告特別控除額` lie entirely inside the bottom-right crop (x ≥ 1222, y ≥ 1100). All three searches failed even before reassembly. On page 1, repeating OCR with `MAC_OCR_DEBUG=1` on the top-right crop showed `支払保険料等の汁` for `支払保険料等の計`. Moving cuts away from text cannot by itself guarantee correct readings inside a crop.

Reproduction on 2026-12-13 with the same release build, OpenCV 5.1.0 and PyMuPDF 2.2:

1. Add page 1 of [O8](https://www.nta.go.jp/taxes/shiraberu/shinkoku/tebiki/2025/pdf/O/O8.pdf) and [O10](https://www.nta.go.jp/taxes/shiraberu/shinkoku/tebiki/2025/pdf/O/O10.pdf) using the O9 page 2 raster settings. Use `ja-JP`, 2x enlargement for all crop variants and single-page reconstruction as above.
2. On landscape images, find contiguous columns with at most 1% dark pixels per column (grayscale below 175). Take the midpoint of the widest run spanning 1% to 12% of image width with center between 40% and 60% of width. Gutter only stops here. Low ink uses the five-row score above.
3. For shape avoidance, use OpenCV `connectedComponentsWithStats` on each half's dark pixels. Keep components of at least 8 pixels in area, at least 3 pixels wide and 4 high, with each dimension at most 4% of the corresponding full image dimension. Within 5% of page height either side of each third, minimize the number of component boxes cut through, then the five-row score.
4. From `pdftotext -bbox`, replace byte `0x07` in O10 with `?` before XML parsing. Select whole words matching `[一-鿿]{2,3}` up to 18 raster pixels high or `[ぁ-んァ-ヿ一-鿿ー]{4,12}` at any height. Count an occurrence if any `PDFDocument.findString` selection with empty options has bounds containing the native word center mapped to PDFKit coordinates. Mirroring the center horizontally gave zero or one hit per spread per variant.

### Other controls

On the first spread, forcing `ja-JP` instead of automatic language selection raised partitioned precision from 68.59% to 79.32% but lowered recall from 66.42% to 63.90%. The extra split with `-l ja-JP -c 0.5` reached 65.16% recall and 80.75% precision with 83.65% character error. Whitening horizontal and vertical rules with 45 or 100 pixel morphological openings reduced Japanese partitioned recall to 62.47% or 60.04%. Setting `--min-text-height 0.004` did not change the Japanese scores. Check the runtime default with `swift -e 'import Vision; print(VNRecognizeTextRequest().minimumTextHeight)'` (0.0 here).
