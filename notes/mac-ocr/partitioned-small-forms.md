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

## Duplicate scan cost

Check geometry before trimming and searching strings in [the duplicate scan](../../Sources/MacOcrCore/SearchablePDF/PartitionedOCR.swift). Both tests must pass. Keep the first matching index and replace winners in place. A spatial index would also have to preserve that order.

On 2026-12-13 (arm64, macOS 27.0.1, Swift 6.4.2), run `MAC_OCR_DEBUG=1 bin/mac-ocr searchable-pdf --merge -l ja-JP --ocr-strategy partitioned -o result.pdf Tests/quality/fixtures/japanese-tax-form.jpg second.jpg O8.jpg O10.jpg` with each release build. Use the O9 page 2, O8 and O10 JPEGs described below. Compared with `a26fc784fab1b815e6cd2abeab6d9adb4fb74b6f`, all four parsed JSONL records matched (524, 484, 573 and 279 observations), as did the 42,403 bytes from `swift Tests/quality/pdf.swift result.pdf`. One run each took 15.67 and 15.55 seconds. That does not establish an end-to-end speedup.

To isolate the scan, seed the accepted list with full-page observations. Replay partition observations in observation ID order, skipping rejections without `supersededBy`. For each recorded pair, process the replacement when the larger ID arrives. Save the accepted list before each update. With `swiftc -O`, alternate first-match scans over those lists, discard one warmup per predicate and take the median of five runs each. Text first took 54, 42, 80 and 21 ms per spread. Geometry first took 0.51, 0.43, 0.61 and 0.15 ms. Both returned the same IDs for all 916 candidates. Both missed three recorded matches between `0〇〇` and `000` on O9 page 2. Use live output for equivalence checks.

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

### Can we add missing labels without losing existing matches?

Even additions outside every accepted box changed which words PDFKit could locate. Keep the current merge rule. On the four spreads above, no rejected partition observation contained a missing query at its native center. Of 580 misses in accepted observations, 407 had no accepted box covering the center. The six enlarged JPEG crops recovered 40 missing strings at the right centers, but only 13 survived a rule excluding any overlap with accepted boxes. Those 13 came with 289 additional observations in total. The query set is incomplete, so this ratio does not measure precision.

To isolate the writer, capture `MAC_OCR_DEBUG=1` output with `-l ja-JP` for the partitioned JPEGs and the six standard crops with shape avoidance. Map each crop's observation and word boxes back to the page. Replay accepted observations through the [invisible text drawing methods](../../Sources/MacOcrCore/SearchablePDF/SearchablePDFWriter.swift) in page order, sorting by x when normalized top coordinates differ by at most 0.01 and by y otherwise. The replay reproduced every baseline hit and miss. PDFKit located 759 of 775 occurrences even on the native PDFs, so some misses can come from the measurement itself.

| Replay | Located / 775 | Gained / lost vs baseline | O9 page 1 word precision |
| --- | ---: | ---: | ---: |
| Partitioned baseline | 193 | 0 / 0 | 79.36% |
| Add disjoint observations | 203 | 11 / 1 | 76.10% |
| Add only disjoint observations with confidence ≥ 0.5 | 198 | 7 / 2 | 78.50% |
| Add only disjoint observations matching `[ぁ-んァ-ヿ一-鿿ー]{2,}` in full | 201 | 9 / 1 | 77.74% |
| Replace with all six crops | 219 | 43 / 17 | 85.19% |
| Fit single words to box width and center vertically | 195 | 2 / 0 | 79.41% |
| Sort strictly by y, then x | 191 | 1 / 3 | 79.24% |
| Fit and sort | 192 | 1 / 2 | 79.24% |

For example, adding disjoint observations left 31 matches for `対応分` on O9 page 2 but lost one native center. Fitting alone kept the center hits on O8, yet the number of highlights with intersection over union above 0.5 against native boxes fell from 39 to 34. A count of matches anywhere on the page would miss both changes.

### How should accepted observations be ordered?

Build [rows that share a horizontal line](../../Sources/MacOcrCore/SearchablePDF/PartitionedOCR.swift) from the bottom up. The pairwise rule in the replay above can put B before A, C before B and A before C. With `(x, y)` values A `(0.3, 0)`, B `(0.2, 0.006)` and C `(0.1, 0.012)`, only A and C are far enough apart to compare by y. The [permutation test](../../Tests/mac-ocrTests/SearchablePDFTests.swift) checks all six input orders. A tall A overlaps both B and C, but B and C only touch. Tracking the largest top coordinate in the row keeps them apart. Sorting by bottom edge and then by x within each row takes O(n log n).

On 2026-12-13 (arm64, macOS 27.0.1), we repeated the four-image release command under [Duplicate scan cost](#duplicate-scan-cost) with the pairwise and row implementations. All 1,860 records in `.ocr.observations` matched. To check search locations, split each output with `pdfseparate result.pdf page%d.pdf` and run the native-center check above on each page. With and without `MAC_OCR_DEBUG=1`, PDFKit kept all 193 located occurrences out of 775 and located two more: `非上場株式の` on O9 page 1 and `所得から差し引かれる金額` on page 2. Result counts per query stayed the same. The number of highlights with intersection over union above 0.5 stayed at 125 overall, but changed by -2, +5, -4 and +1 across the four spreads.

Strict y sorting lost three search locations in replay. Grouping from the top down increased IRS Form 1040 character error from 36.57% to 37.26%, or 38.19% with a 1% page-height limit on row starts. Bottom-up grouping kept it at 36.91%, within the [quality harness](../../Tests/quality/README.md)'s 0.5 percentage point tolerance. To reproduce, run `searchable-pdf --ocr-strategy partitioned -l en-US -o result.pdf Tests/quality/fixtures/irs-form-1040.jpg`, then compare `swift Tests/quality/pdf.swift result.pdf` with the fixture transcript using the [quality metrics](../../Tests/quality/metrics.ts). Word recall rose from 94.88% to 94.99% on the IRS form but fell from 96.73% to 96.53% on the Federal Register. All 12 default quality rows had identical metrics.

On the standalone Japanese fixture with `-l ja-JP --ocr-strategy partitioned`, word recall stayed at 63.90%, order error fell from 18.28% to 18.20% and character error rose from 83.26% to 83.59%. The merged output without debugging started with the same text as the standalone page in both builds. In the merged debug run, page 1 character error rose from 83.48% to 84.42%, outside tolerance. The cause of the extraction difference is unresolved. Check search locations and extracted text separately when evaluating other layouts.

### Does enlarging a raster substitute for more source detail?

No on these spreads. Enlarging helped recover some labels, but genuine 300 DPI renders gave more correctly located searches overall. Most of the gain came from O9 page 1. On O10 the six higher-resolution crops lost four hits and gained one.

| Input and strategy | O9 p1 | O9 p2 | O8 | O10 | Located / 775 | O9 p1 recall / precision / character error (%) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Whole 150 DPI PNG, partitioned | 51 | 63 | 54 | 17 | 185 | 60.82 / 81.37 / 82.72 |
| Two 150 DPI halves at the gutter, unscaled | 52 | 60 | 57 | 16 | 185 | 55.57 / 85.86 / 80.84 |
| Six 150 DPI crops, unscaled | 60 | 68 | 59 | 16 | 203 | 62.60 / 82.04 / 80.20 |
| Six 150 DPI PNG crops enlarged to target size | 67 | 70 | 58 | 18 | 213 | 66.20 / 82.53 / 80.34 |
| Six 300 DPI PNG crops at target size | 127 | 89 | 62 | 15 | 293 | 74.84 / 87.65 / 80.03 |
| Same crops with an 8 px white border | 122 | 95 | 62 | 18 | 297 | 74.19 / 89.30 / 79.29 |
| Unpadded 300 DPI crops reduced to half size | 63 | 70 | 58 | 18 | 209 | 64.95 / 83.03 / 80.10 |
| Reduced crops enlarged back to target size | 81 | 74 | 56 | 18 | 229 | 67.03 / 83.42 / 80.76 |
| Whole 300 DPI PNG, standard | 30 | 54 | 35 | 17 | 136 | 42.08 / 92.91 / 77.14 |
| Whole 150 DPI PNG enlarged to 4961 x 3508, partitioned | 78 | 71 | 63 | 19 | 231 | 76.01 / 72.61 / 86.69 |
| Whole 300 DPI PNG, partitioned | 124 | 89 | 65 | 18 | 296 | 82.34 / 72.44 / 91.59 |

Render the four source pages with `pdftocairo -f PAGE -l PAGE -singlefile -r DPI -png INPUT OUTPUT` at 150 and 300 DPI. Project the same six shape-avoiding rectangles from the JPEG onto each render by rounding scaled edges. For target-size runs, resize each crop to twice the original JPEG crop dimensions. Use OpenCV `INTER_CUBIC` for resizing except `INTER_AREA` for the half-size reduction. Use standard Japanese OCR and replay as above. The reference text only scores the results. For whole pages, search the actual output of `mac-ocr searchable-pdf -l ja-JP --ocr-strategy STRATEGY -o result.pdf page.png`. Adding `--min-text-height 0.008` to standard OCR gave identical center hits.

With production partitioning, enlarging the whole 150 DPI page gained 53 hits and lost seven. Rendering directly at 300 DPI gained another 77 and lost 12 relative to enlargement. On O9 page 1, word recall rose at both steps but precision fell and character error increased. A second 300 DPI run and an `auto` run reproduced every hit and miss. `auto` selected partitioning on all four 300 DPI spreads.

Six unscaled crops gained 36 hits and lost 18 against the two unscaled halves. The 300 DPI crops gained 90 hits and lost 10 against the enlarged 150 DPI crops. Against whole-page 300 DPI partitioning they gained 29 and lost 32. Of those 32 losses, 27 native boxes lay more than 32 target pixels inside a crop. For 24 of those 27, no accepted crop observation containing the string covered its center. Moving cuts to avoid bisecting labels cannot explain most of the losses.

Adding a white border outside each 300 DPI crop and adjusting the box mapping gained 37 hits and lost 33 against unpadded crops. Against production partitioning it gained 27 and lost 26. For the 174 occurrences where the native PDF returned exactly one result at the right location, padded crops located 103 and production located 100. Summing results beyond the first per query gave zero and 13 respectively. Extra results suggest duplication but do not prove it.

The padded crops also traded recall for precision on every spread. For this separate check, compare PDFKit text against `pdftotext -f PAGE -l PAGE INPUT -`, normalize both with NFKC, remove whitespace and count overlapping four-character sequences within `[ぁ-んァ-ヿ一-鿿ー]{4,}` runs. Sum the smaller count for each sequence and divide by reference or output count for recall or precision. This ignores reading order beyond each sequence.

| Spread | Partitioned 300 DPI recall / precision (%) | Padded crops recall / precision (%) |
| --- | ---: | ---: |
| O9 page 1 | 56.7 / 57.2 | 52.9 / 67.7 |
| O9 page 2 | 27.1 / 71.5 | 24.6 / 79.0 |
| O8 page 1 | 47.3 / 74.1 | 41.4 / 83.0 |
| O10 page 1 | 95.1 / 69.8 | 94.1 / 94.9 |

The six unpadded 300 DPI inputs took 3.00 to 4.33 seconds per spread with `--merge` in one run, excluding crop preparation and replay. Complete forced partitioned PDFs took 6.49 to 14.52 seconds across two 300 DPI runs. The timings cover different work and do not establish a speedup.

As a separate diagnostic, isolate horizontal queries no taller than 18 pixels on the 2480 x 1753 grid. Pad native bounds by 3 pixels at 150 DPI or 6 at 300 DPI, enlarge by 3x or 1.5x respectively and pack in query order on white sheets up to 2000 pixels per side. Use the largest 300 DPI enlarged patch per spread plus 48 pixels in each dimension as the cell size and inset patches by 24 pixels. Count a match if an observation centered in the cell contains the query. Of 635 occurrences (none on O10), 150 DPI PNGs gave 141 matches and 300 DPI PNGs gave 222 (+85/-4). Requiring the whole observation to equal the query gave 112 and 198. These sheets use reference coordinates and artificial spacing. They cannot predict performance on scans.

At 150 DPI, 341 cells had no observation centered inside and 153 had observations without a substring match. At 300 DPI those counts were 262 and 151. More cells received text, but a centered observation alone is a poor proxy for a readable label.

All four spreads come from one guide. Reconsider a change only with independent forms and real scans, checking paired gains and losses, transcript precision, duplicates, reading order and end-to-end time. These renders do not establish a scanner DPI threshold.

### Other controls

On the first spread, forcing `ja-JP` instead of automatic language selection raised partitioned precision from 68.59% to 79.32% but lowered recall from 66.42% to 63.90%. The extra split with `-l ja-JP -c 0.5` reached 65.16% recall and 80.75% precision with 83.65% character error. Whitening horizontal and vertical rules with 45 or 100 pixel morphological openings reduced Japanese partitioned recall to 62.47% or 60.04%. Setting `--min-text-height 0.004` did not change the Japanese scores. Check the runtime default with `swift -e 'import Vision; print(VNRecognizeTextRequest().minimumTextHeight)'` (0.0 here).
