# Cross-process Vision concurrency (`flock` slot limiter)

**Decision (2026-12-08, commit `2f626a9`):** Do not add a cross-process `flock` slot limiter in [VisionRuntime.swift](../../Sources/MacOcrCore/Runtime/VisionRuntime.swift). Keep in-process serialization via `VisionRuntime` and let macOS schedule concurrent independent `mac-ocr` processes without artificial lock slots.

## Context & hypothesis

In-process Vision requests are serialized by `VisionRuntime` (`actor VisionRuntime`) to avoid GCD dispatch-pool exhaustion inside one process. Separate processes (parallel CLI invocations, worker threads, or multiple Node processes) do not share `VisionRuntime`.

After observing a ~4.5-minute system-wide Vision stall during an earlier test run where ~50 concurrent processes hit timeouts and were killed mid-inference, we evaluated whether bounding cross-process Vision concurrency with `N` per-user `flock` lock files (`slot-0.lock` .. `slot-(N-1).lock` in `FileManager.default.temporaryDirectory`) would improve stability or multi-process throughput.

## Experiment

**Environment:** macOS 27.0.1, `arm64`, 12 CPUs, Node v26.13.0, release binary built from commit `2f626a9` with a temporary `MAC_OCR_VISION_SLOTS` prototype inside `VisionRuntime.run` (non-blocking round-robin `flock(fd, LOCK_EX | LOCK_NB)` starting at `getpid() % N`, falling back to blocking `flock(fd, LOCK_EX)` on the starting slot).

### 1. Initial sweep (cold Japanese Vision model confounder)

Running `0 (off) → 1 → 2 → 4 → 8` after warming only `Tests/fixtures/document-photo.png` produced:

| `MAC_OCR_VISION_SLOTS` | `p4` mixed (ms) | `p8` mixed (ms) | `p16` mixed (ms) | `p32` mixed (ms) | `dense8` (`federal-register.jpg` + `japanese-tax-form.jpg`) (ms) |
| :- | -: | -: | -: | -: | -: |
| `0 (off)` | 406 | 618 | 912 | 2,359 | 88,310 |
| `1` | 767 | 1,404 | 2,709 | 5,390 | 7,638 |
| `2` | 625 | 951 | 1,781 | 3,538 | 4,238 |
| `4` | 382 | 663 | 1,197 | 2,319 | 4,597 |
| `8` | 376 | 550 | 1,097 | 1,640 | 2,343 |

Because `0 (off)` ran first before `japanese-tax-form.jpg` was warmed, the 88.3s `dense8` result was potentially confounded by a one-time Vision language-model load.

### 2. Warm alternating comparison (`8 → 4 → 0 → 8 → 4 → 0`)

After warming both `Tests/quality/fixtures/federal-register.jpg` and `Tests/quality/fixtures/japanese-tax-form.jpg`, alternating runs eliminated order and cold-start bias:

| `MAC_OCR_VISION_SLOTS` | `dense8` run 1 / run 2 (ms) | `dense16` run 1 / run 2 (ms) |
| :- | -: | -: |
| `0 (off)` | **2,366 / 2,313** | **3,708 / 3,745** |
| `8` | 2,431 / 2,495 | 4,551 / 4,683 |
| `4` | 3,741 / 3,891 | 6,965 / 7,436 |

### 3. High-concurrency burst (`p=48` mixed `document-photo.png` + `multipage.pdf`)

| `MAC_OCR_VISION_SLOTS` | `p48` (ms) | Errors / hangs |
| :- | -: | -: |
| `0 (off)` (run 1) | 2,503 | 0 |
| `8` | 2,435 | 0 |
| `12` | 2,129 | 0 |
| `0 (off)` (run 2) | 2,690 | 0 |

## Rationale

- **Worse throughput on dense workloads:** Unbounded execution (`0`) was ~18-20% faster than 8 slots and ~2x faster than 4 slots on `dense16`. Static slot assignment (`getpid() % N`) causes head-of-line blocking when two slow pages hash to the same slot while other slots are idle.
- **No instability under normal high concurrency:** 48 simultaneous processes completed in ~2.5s with zero errors. The earlier 4.5-minute stall was associated with processes being killed mid-inference during a timeout storm, not normal concurrent load.
- **Unjustified complexity:** Persisting lock files in `NSTemporaryDirectory()` adds disk state and failure modes without a measured win.

## Revisit conditions

Re-evaluate cross-process concurrency limiting only if:

- A reproducible workload demonstrates Vision/ANE hangs, swapout growth, or OOM under normal (non-killed) multi-process bursts on lower-memory or lower-core Macs (for example, 8 GB / 8-core machines).
- A queueing mechanism without static-slot head-of-line blocking (such as a counting semaphore or central scheduler) is needed to bound aggregate memory across multi-page PDF batches.
