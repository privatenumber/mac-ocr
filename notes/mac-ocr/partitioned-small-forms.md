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
