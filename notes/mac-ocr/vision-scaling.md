# Scaling text recognition

The existing [OCR service](../../Sources/MacOcrCLI/OCRService.swift) can process independent documents in parallel across processes without changing the recognizer. Four warm processes roughly doubled throughput on a mixed workload. Eight increased throughput further but used about twice the physical memory of four. These are measurements on one machine, not a universal worker limit.

The Swift [RecognizeTextRequest](https://developer.apple.com/documentation/vision/recognizetextrequest) API is worth revisiting for batches if it can preserve recognition quality. It ran faster at width four, but it changed the Japanese result and did not improve serial latency here. A switch would also need a fallback before macOS 15. Keep the [legacy serialization guard](../../Sources/MacOcrCore/Runtime/VisionRuntime.swift) when testing process-level parallelism. See also the [cross-process lock experiment](./cross-process-vision-concurrency.md).

## Reproduce

Measured 2026-12-13 on 12-core Apple Silicon with 64 GB RAM, macOS 27.0.1, Swift 6.4.2 and Node 26.13.0. Run from the repository root on macOS 15 or later.

Run `pnpm test:node`, `pnpm quality` and `pnpm build` one at a time in each checkout. Build last for release measurements. The [package scripts](../../package.json) copy debug and release executables to the same `bin/mac-ocr` path, and the release build runs `strip` there. SwiftPM's build lock does not cover these steps.

In one overlapping build and Node test run, macOS killed four processes from the same Node parent at launch with `SIGKILL (Code Signature Invalid)`. The reports showed two executable UUIDs, and one reported `CODESIGNING`, code 2, `Invalid Page`. This points to a binary replacement during launch, but the reports cannot identify the exact write. Running `pnpm test:node` alone afterward passed all 78 tests.

```sh
pnpm build
swiftc -O -target "$(uname -m)-apple-macos15" bench/vision.swift -o .vision-bench
light=Tests/fixtures/document-photo.png
dense=Tests/quality/fixtures/federal-register.jpg
for mode in legacy modern service; do
  ./.vision-bench "$mode" 1 12 "$light"
  ./.vision-bench "$mode" 1 12 "$dense"
  ./.vision-bench "$mode" 1 32 "$light" "$dense"
done
for mode in modern service; do
  for width in 2 4 8; do
    ./.vision-bench "$mode" "$width" 32 "$light" "$dense"
  done
done
```

The [probe](../../bench/vision.swift) warms each slot on each input, then assigns alternating images to the next free slot. Each result must match the warm text for that mode and input. Raw Vision modes reuse image objects. Service mode includes file loading, OCR postprocessing and JSON transport. It bypasses the Node queue. Latency starts at dispatch and excludes queue time. Memory is the largest sum of `ri_phys_footprint` sampled at completions, for the probe in raw modes or just the children in service mode. It can miss transient peaks and excludes external system services.

## Results

Warm serial median latency in milliseconds (12 requests per image):

| Mode | Photo | Federal Register |
| --- | ---: | ---: |
| Legacy | 71.2 | 462.9 |
| Swift | 146.1 | 520.7 |
| Service | 73.5 | 515.8 |

Mixed workload (16 photos and 16 Federal Register pages):

| Mode | Width | Images/s | p95 ms | Sampled MiB |
| --- | ---: | ---: | ---: | ---: |
| Legacy | 1 | 4.08 | 457.8 | 144.7 |
| Swift | 1 | 3.30 | 516.7 | 136.6 |
| Swift | 2 | 6.67 | 539.1 | 187.3 |
| Swift | 4 | 10.11 | 746.4 | 241.0 |
| Swift | 8 | 11.07 | 1364.2 | 442.1 |
| Service | 1 | 3.82 | 462.1 | 60.5 |
| Service | 2 | 4.32 | 487.3 | 104.6 |
| Service | 4 | 7.28 | 605.1 | 217.0 |
| Service | 8 | 10.54 | 774.4 | 443.5 |

Repeating service mode with 64 requests in descending width order gave 10.96, 7.46 and 3.55 images/s at widths eight, four and one. A single CLI invocation with `bin/mac-ocr --format jsonl` and the same two paths repeated 16 times emitted 32 records in 9.28 seconds. That includes startup and structured output. Raw Swift results do not establish an end-to-end CLI speedup.

## Recognition parity

The observed minimum text height was 0 for legacy and 0.03125 for Swift. The latter missed all 14 observations in `small-text-large-page.png`. Using the legacy threshold with automatic language detection made the ordered top text and bounding boxes equal on five of six images. Only `japanese-tax-form.jpg` differed. Its word recall improved slightly, but both character and order error increased. These are raw observations before CLI layout processing.

```sh
./.vision-bench compare 1 1 Tests/fixtures/document-photo.png Tests/quality/fixtures/*.jpg Tests/quality/fixtures/*.png | node --input-type=module -e '
import fs from "node:fs";
import { characterErrorRate, wordRecall, orderError } from "./Tests/quality/metrics.ts";
for (const line of (await new Response(process.stdin).text()).trim().split("\n")) {
  const [path, defaults, equal, legacy, modern] = JSON.parse(line);
  console.log(path, defaults, equal);
  if (path.includes("quality")) {
    const truth = fs.readFileSync(path.slice(0, -3) + "txt", "utf8");
    for (const text of [legacy, modern]) {
      console.log([characterErrorRate, wordRecall, orderError].map(metric => metric(text, truth).toFixed(4)));
    }
  }
}'
```

```text
Tests/quality/fixtures/japanese-tax-form.jpg 180 false
[ '0.7528', '0.4651', '0.2128' ]
[ '0.7540', '0.4816', '0.2235' ]
Tests/quality/fixtures/small-text-large-page.png 0 true
```

## Explicit language validation

Keep [language validation](../../Sources/MacOcrCLI/Options/RecognitionOptions.swift) per request. Requests without explicit languages skip it. A persistent cache would save about 24 microseconds per explicit request and could retain the empty list that [the Vision query](../../Sources/MacOcrCore/Engines/OCREngine.swift) returns on failure. Revisit only if profiling shows that validation accounts for a material share of service latency.

On arm64 macOS 27.0.1 with Swift 6.4.2 (`swift -O -`), time ten batches of 1,000 lookups with `DispatchTime.now().uptimeNanoseconds`. Discard the first batch and take the median of the remaining nine. In each iteration, use an autorelease pool, alternate `en-US` and `EN-us`, lowercase the key and sum the matched string lengths. Compare creating a `VNRecognizeTextRequest`, setting its recognition level, querying `supportedRecognitionLanguages()` and building the lowercase dictionary on each iteration with reusing one dictionary per level.

Accurate mode (33 languages) took 24.24 microseconds per lookup versus 0.056 with reuse. Fast mode (6 languages) took 22.52 versus 0.063. These timings exclude argument parsing and recognition.

## Node admission versus native throughput

With Node 26.13.0 and a missing executable, 16 simultaneous `ocr()` calls made 16 launch attempts in v2.0.0 and four with pool-wide failure handling. All 16 rejected with `spawn:ENOENT`. The [concurrency tests](../../Tests/specs/concurrency.ts) restore the executable before Node delivers the errors so an unintended retry would succeed. Keep this decision in the pool: dedicated streams share the launch code but have no claim on queued calls.

Run this separately to include startup, waiting and admission failures. The serial baseline with a 512-entry waiting queue returned 513 correct results and 487 capacity errors in 13.38 s. Adding workers alone cannot admit this burst: even eight active workers plus 512 waiting calls would reject 480.

```sh
node --input-type=module -e '
import { ocr } from "./src/index.ts";
const start = performance.now();
const results = await Promise.allSettled(Array.from({ length: 1000 }, () => ocr("Tests/fixtures/hello.png")));
console.log({
  correct: results.filter(result => result.value === "Hello World").length,
  full: results.filter(result => result.reason?.code === "queue_capacity_exceeded").length,
  seconds: (performance.now() - start) / 1000
});
'
```

The four-worker [Node service](../../src/service.ts) with 1,024 waiting slots returned `correct: 1000, full: 0` in all three runs. The first took 146.97 s during [model compilation](#cold-starts-on-apple-silicon). Two more bursts in a fresh Node process took 6.57 s and 6.35 s.

To compare application concurrency on the same mixed inputs, run one call at a time, then four at a time in the same process. This includes startup for the first worker and then the three additional workers. The two runs produced two distinct nonempty outputs each at 3.56 and 11.22 images/s respectively. This measures throughput, not text accuracy.

```sh
node --input-type=module -e '
import { ocr } from "./src/index.ts";
const paths = ["Tests/fixtures/document-photo.png", "Tests/quality/fixtures/federal-register.jpg"];
for (const width of [1, 4]) {
  const start = performance.now();
  const results = [];
  let i = 0;
  await Promise.all(Array.from({ length: width }, async () => {
    while (i < 32) {
      const index = i++;
      results[index] = await ocr(paths[index % 2]);
    }
  }));
  console.log(width, new Set(results).size, results.every(Boolean), 32000 / (performance.now() - start));
}'
```

A stream can pause after a page while its consumer awaits another OCR call. A shared limit that lets paused streams hold every slot would deadlock that consumer. The [concurrency tests](../../Tests/specs/concurrency.ts) pause four streams, await `ocr()` and verify that cancellation frees a worker without another `next()`.

## Cold starts on Apple Silicon

On this machine, four simultaneous first calls amplified the cost of compiling Vision models for the Apple Neural Engine. During the 146.97 s burst, `ANECompilerService` logged 12 non-overlapping network compilations totaling 143.47 s. The last ended 0.47 s before the burst finished. Recognition overlapped compilation, so these durations are not additive.

Within each group of four compilations, the number of `Dram Required` entries and their sum matched. After each of the last four compilations, a different worker logged its first `assetsForQuery` within half a second. The model paths were redacted. In a repeat with a fresh signing identifier, `sample <worker-pid> 1 10` showed the Vision recognition queue waiting in `-[_ANEClient compileModel:options:qos:error:]` via `xpc_connection_send_message_with_reply_sync`.

For each cold trial, copy `bin/mac-ocr` to a new temporary executable and run `codesign -f -s - -i "local.ocr.$(uuidgen)" "$copy"` on the copy. For Node, redirect `child_process.spawn` to that copy for `--service` and run the 1,000-call benchmark above. For the staged trial, await one of the calls before submitting the other 999. For the warm repeat, start fresh workers with the same executable. All calls returned `Hello World`.

| Trial | First response per worker (seconds from start) | Total seconds | Network compilations |
| --- | --- | ---: | ---: |
| Cold, one call then 999 | 44.84, 45.07, 45.07, 45.07 | 51.41 | 3 |
| Cold, all at once | 93.50, 111.70, 129.50, 147.27 | 147.27 | 12 |
| Warm, all at once | 0.26, 0.26, 0.27, 0.27 | 6.60 | 0 |

Running `"$copy" Tests/fixtures/hello.png` directly took 44.56 s with three compilations, then 0.14 s with none. These trials changed both the filename and the signing identifier. [Separate controls](#model-reuse-across-cli-upgrades) show why that matters.

For homogeneous batches, starting with one small image can avoid duplicate work. Keep this a caller choice: gating the [worker pool](../../src/service.ts) on the first result would let a slow or stalled document block unrelated calls even when the models are warm. The [concurrency tests](../../Tests/specs/concurrency.ts) require progress while other workers are blocked.

To check another burst, run this immediately afterward and restrict the time window to the benchmark. Substitute the executable name for `mac-ocr` if the copy has a different name. The compiler log covers the whole machine. Pair each `Start` and `End` by thread and compare the timestamps with worker activity.

```sh
/usr/bin/log show --last 5m --style compact --predicate \
  '(process == "ANECompilerService" AND (eventMessage CONTAINS "compilation of network" OR eventMessage CONTAINS "Dram Required")) OR (process == "mac-ocr" AND eventMessage CONTAINS "assetsForQuery")'
```

## Model reuse across CLI upgrades

Keep the executable name and signing identifier stable. On the Mac above, changing the install directory or alternating the published v1.2.1 and candidate binaries did not force recompilation. Changing the executable name or switching between signing identifiers under one name did. These observations describe reuse, not the internal cache key or proof that macOS deleted a particular file.

### Controls

Measured 2026-12-13 with the release build from the scheduling benchmark. Each invocation started a separate CLI process on `Tests/fixtures/hello.png` and returned `Hello World`. Time each command with `/usr/bin/time -p` and compare its interval with the compiler log above. Use `codesign -dv --verbose=4 "$copy"` to compare `Identifier` and `CDHash` (the code directory hash).

| Change from a warm executable | Elapsed seconds | Network compilations |
| --- | ---: | ---: |
| Copy to a different directory, same filename and signature | 0.24 | 0 |
| Copy under a fresh filename, same signature | 44.56 | 3 |
| Use that second name in another directory, same signature | 0.40 | 0 |
| Alternate signing identifiers A, B, A, B, A under the first name | 0.17, 46.81, 46.57, 44.98, 45.95 | 0, 3, 3, 3, 3 |

For the alternating test, copy one binary into two directories under the same name. Sign each copy with a different UUID as above, then warm A and run the sequence. Between the last B and A, the second filename with A's signature still took only 0.14 s. This argues against a machine-wide cache flush. Signing also changes the hash, so test a real upgrade before attributing misses to every binary change.

### Published package versus candidate

Extract `package/bin/mac-ocr` from the [v1.2.1 tarball](https://registry.npmjs.org/mac-ocr/-/mac-ocr-1.2.1.tgz). Both it and `bin/mac-ocr` had identifier `mac-ocr` but different hash prefixes (`6231fa96` and `acee537c`). Alternating candidate, published, candidate, published, candidate under `mac-ocr` took 0.15, 0.53, 0.13, 0.11 and 0.13 s with no compilations. Both builds had run on this machine before.

To rule out two independently warm builds, start with a fresh shared filename. Set `published` to the extracted executable. Use a new directory for each invocation to simulate separate installs.

```sh
name="u$(uuidgen | cut -c1-8)"
for source in "$published" bin/mac-ocr "$published" bin/mac-ocr; do
  copy="$(mktemp -d)/$name"
  cp "$source" "$copy"
  /usr/bin/time -p "$copy" Tests/fixtures/hello.png
done
```

The first published run took 42.37 s with three compilations. The candidate took 0.54 s, then the published and candidate copies took 0.18 and 0.21 s. None of the last three compiled. A different hash alone did not force a miss in this pair.

### Recognition settings and frequency

With another fresh filename, `"$copy" Tests/fixtures/hello.png --fast` took 0.17 s. The first default call still took 45.47 s with three compilations. The next 100 default launches (`for i in {1..100}; do /usr/bin/time -p "$copy" Tests/fixtures/hello.png; done`) took 0.13 to 0.19 s each with no compilations. After warming the default recognizer in the upgrade test, `-l en-US`, `-l ja-JP` and a second `-l ja-JP` took 0.13, 0.22 and 0.24 s with no compilations. An English greeting does not test recognition of Japanese documents. Keep the [dense fixture warm-up](./cross-process-vision-concurrency.md) for mixed workloads.

[Apple's Core ML team](https://developer.apple.com/videos/play/wwdc2023/10049/?time=693) describes specialized assets tied to the **model's** path and configuration, intended to survive app launches and reboots. Apple lists low disk space, system updates and deleting or changing the compiled model as reasons for eviction. The [Vision engine](../../Sources/MacOcrCore/Engines/OCREngine.swift) submits `VNRecognizeTextRequest` rather than loading a Core ML model itself. Apple's explanation does not specify Vision's executable identity rules. We did not test reboots, disk pressure or OS updates.

[WhisperKit v1.1.1](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/WhisperKit.swift#L90-L98) makes prewarming optional. A [WhisperKit report](https://github.com/argmaxinc/argmax-oss-swift/issues/304) distinguishes repeated slow Xcode launches from fast TestFlight relaunches. Neither gives a rate for Vision CLI users. The 100 launches cover 14 seconds on one machine. Estimating user frequency requires observations across independent installs, machines and OS updates, with compiler traces to distinguish misses from slow documents.

Keep [batch staging optional](../../docs/NODE.md#concurrency). A persistent "warmed" flag could outlive the OS cache, and warming at install time would run recognition even for callers who only use the fast recognizer. Revisit automatic staging if representative traces show frequent duplicate compilation and the scheduler can still make progress when the first input stalls.

### What a warm-up image covers

Use representative text. A successful request can leave part of the pipeline cold. On 2026-12-13, each command below ran in a new process on the same Mac. Compare the intervals with the compiler log above.

```sh
copy="$(mktemp -d)/blank$(uuidgen | cut -c1-6)"
cp bin/mac-ocr "$copy"
/usr/bin/time -p "$copy" languages
for image in empty hello hello; do
  /usr/bin/time -p "$copy" "Tests/fixtures/$image.png"
done
```

Listing languages took 0.45 s without compilation. The blank image returned no text in 24.56 s with two network compilations. The first `Hello World` took another 27.34 s with one compilation. The repeat took 0.14 s with none. Two subsequent runs of `"$copy" Tests/quality/fixtures/japanese-tax-form.jpg -l ja-JP` took 1.56 s each with no further compilation.

Language choice mattered even with identical pixels. With another fresh filename, run `"$copy" Tests/fixtures/hello.png -l "$lang"` for `ja-JP`, `ja-JP`, `en-US`, `en-US` in order. All four returned `Hello World`. They took 24.02, 0.22, 25.34 and 0.15 s, with two, zero, one and zero compilations respectively. Recognizing English text with Japanese settings did not warm the English request.

[OhMyShot's two-pass measurements](https://github.com/MMFoundation/OhMyShot/blob/99999bd29e3dabd041322fd280d048438fb69d38/Docs/perf.md?plain=1#L2798-L2826) and [Lawson Digital Innovation's Swift Vision measurements](https://techblog.ldi.co.jp/entry/2026/12/08/145027) distinguish detection and orientation from Latin recognition. That would explain the split, but our compiler logs redact network names. The blank run already created entries under `~/Library/Caches/<executable>/com.apple.e5rt.e5bundlecache/26A434/`. Directory existence therefore cannot establish readiness. We found no public readiness query in the macOS 27.2 SDK's Vision headers or Swift interfaces.

Distinguish slow success from recognition failure. [Snapzy's three-day log](https://github.com/duongductrong/Snapzy/issues/842) includes three subsecond successes, a failed request and a 97.7 s success on one M1 Mac. On macOS 27.0, [macshot](https://github.com/sw33tLie/macshot/issues/439) reported empty results even on fast repeats and [Easydict](https://github.com/tisfeng/Easydict/issues/1376) correlated missing text with E5RT errors. Check expected text as well as elapsed time. These reports do not establish a recompilation rate for successful CLI calls.
