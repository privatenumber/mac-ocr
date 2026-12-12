# Streaming memory

Keep `await Task.yield()` after each page in [OCRService.swift](../../Sources/MacOcrCLI/OCRService.swift), as in [BatchRunner.swift](../../Sources/MacOcrCore/Runtime/BatchRunner.swift). Waiting for Node's `next` line limits work to the page the consumer requested, but that blocking read alone did not prevent native memory growth.

## Reproduction

Run `pnpm build`, then `node bench/stream.ts`. The [benchmark](../../bench/stream.ts) alternates a PNG and a three-page PDF 500 times through one worker. It checks text and order, samples worker RSS after the first page and every 100 pages, and reports Node's peak RSS. Run it separately from other Vision workloads because [concurrent processes can stall recognition](./cross-process-vision-concurrency.md).

On 2026-12-13 (Apple M2 Max, macOS 27.0.1, Node 26.13.0), the release build with the yield completed all 2,000 pages in 78.8 seconds:

```text
{ pages: 500, workerKiB: 110000, nodeKiB: 97312 }
{ pages: 1000, workerKiB: 112096, nodeKiB: 91888 }
{ pages: 1500, workerKiB: 118240, nodeKiB: 91920 }
{ pages: 2000, workerKiB: 121104, nodeKiB: 91936 }
```

Without the yield, worker RSS reached 650,288 KiB at page 500 and 1,709,504 KiB at page 1,500 before Vision failed. Wrapping page loading in an autorelease pool still gave 1,178,720 KiB at page 1,000. The experiment does not identify which allocations the runtime retained or establish the cause of the Vision errors.

Repeat this comparison before removing the yield or changing the worker loop. The useful signal is sustained growth with page count. Samples can miss transient peaks, and these repeated fixtures do not establish a memory ceiling for other documents.
