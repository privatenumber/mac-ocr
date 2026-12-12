# Contributing to mac-ocr

## Run it locally

Install full Xcode with Swift 6 and Swift Testing. Command Line Tools alone aren't enough for the tests. CI uses Xcode 26.4.1. For the Node.js API and package scripts, use the Node.js version in [.nvmrc](.nvmrc) and the pnpm version in [package.json](package.json).

From the repository root:

```sh
pnpm install --frozen-lockfile
swift run mac-ocr Tests/fixtures/hello.png
```

`swift run` builds the CLI and prints the text in the image. To try a change to PDF output:

```sh
swift run mac-ocr searchable-pdf Tests/fixtures/scanned-200dpi.pdf -o .build/scan.pdf
open .build/scan.pdf
```

## Design principles

- **Keep recognition local.** A local document should work offline, without an account or API key.
- **Make the common case short.** A filename is enough to get plain text. Keep diagnostics off stdout so the same command works in a pipeline.
- **Use major versions for breaking changes.** If a simpler interface requires removing a flag or changing an output schema, document the migration and mark the commit as breaking.
- **Check what users get.** Compare recognized text on real inputs. For searchable PDFs, also check what you can find, select, and copy. A page that looks right can still have a misplaced text layer.
- **Measure speed and quality together.** Compare the same inputs and settings on the same Mac. Separate first use from warm runs, and check memory on long documents. See the [engineering notes](notes/mac-ocr/README.md) for experiments and trade-offs.
- **Keep older Macs in scope.** Gate features that require newer frameworks. The [deployment targets](notes/mac-ocr/macos-compatibility.md) are macOS 10.15 on Intel and 11 on Apple Silicon.

## Where to make a change

- [MacOcrCore](Sources/MacOcrCore/) owns input decoding, recognition, geometry, and PDF composition. Keep argument parsing out of the core. Use [BatchRunner](Sources/MacOcrCore/Runtime/BatchRunner.swift) to load OCR pages on demand and continue after individual failures. Keep Vision calls synchronous inside `VisionRuntime` so a second request can't enter while the first is suspended.
- [MacOcrCLI](Sources/MacOcrCLI/) owns commands, shared flags, output paths, and errors. [The executable](Sources/mac-ocr/main.swift) also starts the internal service used by Node.js.
- [The Node.js API](src/) calls the same binary. Check the [concurrency limits](docs/NODE.md#concurrency) when changing worker lifetime, cancellation, or queueing.
- Put runnable examples in the [README](README.md) and detailed behavior in the [CLI](docs/CLI.md) or [Node.js](docs/NODE.md) reference. Update the [bundled skill](skills/mac-ocr/SKILL.md) when an agent needs a different command or decision. Swift embeds it at build time.

## Verify a change

For recognition changes and refactors that should preserve output, run `pnpm quality` **before and after** the change. Follow the [quality harness guide](Tests/quality/README.md) to compare results.

Run these checks in order:

```sh
swift test --no-parallel
pnpm typecheck
pnpm lint
pnpm test:node
```

Swift tests call Vision both in process and through the CLI. Run them serially to avoid contention. To focus on a suite, use `swift test --no-parallel --filter SkillsTests`.

Run `pnpm test:node`, `pnpm quality`, and `pnpm build` **one at a time** in each checkout. All three replace `bin/mac-ocr`. A concurrent build can invalidate a running test's executable. Run `pnpm build` last if you need the release binary.

For an intentional JSON, JSONL, or machine-readable error schema change, regenerate the [snapshots](Tests/mac-ocrTests/Snapshots/) and review the diff:

```sh
MAC_OCR_UPDATE_SNAPSHOTS=1 swift test --no-parallel --filter SchemaSnapshotTests
```

## Check the package

Use **Xcode 26.4.1** for packaging. Xcode 27.2 raises the minimum macOS version to 12 on both architectures, so the deployment check fails. If you have multiple Xcode versions, set `DEVELOPER_DIR` to the `Contents/Developer` directory inside Xcode 26.4.1.

`pnpm build` produces a universal Swift executable and bundles the Node.js API into `dist/`. To test what npm users install, run the [compatibility workflow](.github/workflows/compatibility.yml) steps locally:

```sh
npm pack --foreground-scripts
bash scripts/smoke-package.sh mac-ocr-*.tgz
```

Start with no other `mac-ocr-*.tgz` files in the current directory. Packing runs the release build and checks both architectures and their deployment targets.

## Commit messages

[semantic-release](https://github.com/semantic-release/semantic-release) uses the Angular preset. Use `feat:` for a minor release, `fix:` or `perf:` for a patch. Changes such as `docs:`, `test:`, and `refactor:` don't trigger a release on their own.

For a breaking change, include a `BREAKING CHANGE:` footer with migration instructions. The `!` shorthand alone doesn't trigger a major release.

```text
feat(ocr): restructure result schema

BREAKING CHANGE: read the input path from source.path instead of file.
```
