# Embedding the agent skill

The [release build](../../package.json) copies only the universal executable from SwiftPM into `bin`. A separate resource bundle or a lookup relative to the npm package would leave a copied executable without its skill. The [build plugin](../../Plugins/SkillPlugin/SkillPlugin.swift) and [generator](../../Sources/EmbedSkill/main.swift) compile the UTF-8 files under `skills/mac-ocr` into one dictionary. This gives the command a relative-path index without maintaining a second list of files. Revisit the text representation if the skill needs binary assets.

With Apple Swift 6.4.2 on macOS, adding `skills/mac-ocr/references/example.md` containing `Nested file test.` and running `swift run mac-ocr skills references/example.md` printed `Nested file test.` without a clean build. `mac-ocr skills` listed `references/example.md`. To check standalone distribution, run `pnpm build`, copy only `bin/mac-ocr` into an empty directory, and run `PATH='' ./mac-ocr skills SKILL.md` there. Its output must match the [source file](../../skills/mac-ocr/SKILL.md) byte for byte.

## Concurrent installation

The [installer](../../Sources/MacOcrCLI/Skills/SkillInstaller.swift) locks the parent skills directory because the `mac-ocr` entry can be absent or move to a backup during an update. Locking the entry itself would let another process lock a different copy. The lock must cover the initial check through cleanup: exclusive renames alone let two installers decide to update, then one can fill the destination while the other tries to restore its backup. Darwin's `open(2)` flag `O_EXLOCK` acquires an advisory lock without a separate lock file. Keep the backup validation and exclusive renames because unrelated writers may ignore the lock.

Run `swift test --filter concurrentUpdatesReplaceOneCopy` to exercise [12 CLI processes updating one stale copy](../../Tests/mac-ocrTests/CLITests/SkillsTests.swift). On macOS 27.0.1 the unlocked run reported `File exists` and left an extra directory. With locking, one process reported `Updated` and the other 11 reported `Up to date`.
