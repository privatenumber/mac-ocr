# `mac-ocr` notes

Project policy, architecture experiments, and evaluated alternatives for `mac-ocr`.

| Note | Summary |
| --- | --- |
| [cross-process-vision-concurrency.md](./cross-process-vision-concurrency.md) | Rejected evaluation of a per-user `flock` slot limiter across independent `mac-ocr` processes |
| [document-recognition-markdown.md](./document-recognition-markdown.md) | Evaluation of macOS 26+ `RecognizeDocumentsRequest` and why it ships as `--format markdown` |
| [embedded-skill.md](./embedded-skill.md) | How the standalone binary gets the skill and its file index |
| [macos-compatibility.md](./macos-compatibility.md) | How to check the deployment target of each architecture before publishing |
| [partitioned-small-forms.md](./partitioned-small-forms.md) | Why extra OCR passes on a dense Japanese form hurt searchable PDF quality |
| [streaming-memory.md](./streaming-memory.md) | Why the OCR service yields between pages and how to check memory growth |
| [vision-scaling.md](./vision-scaling.md) | Recognition differences, worker throughput, cold starts and model reuse across CLI upgrades |
