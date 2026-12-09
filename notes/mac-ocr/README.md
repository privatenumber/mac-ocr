# `mac-ocr` notes

Project policy, architecture experiments, and evaluated alternatives for `mac-ocr`.

| Note | Summary |
| --- | --- |
| [cross-process-vision-concurrency.md](./cross-process-vision-concurrency.md) | Rejected evaluation of a per-user `flock` slot limiter across independent `mac-ocr` processes |
| [document-recognition-markdown.md](./document-recognition-markdown.md) | Evaluation of macOS 26+ `RecognizeDocumentsRequest` and why it ships as `--format markdown` |
