# macOS compatibility

Check the executable that npm packs. The minimum in [Package.swift](../../Package.swift) alone does not tell you which macOS versions can load it. The [release workflow](../../.github/workflows/release.yml) checks the initial build, and [prepack](../../package.json) repeats the check because it rebuilds the executable with the release version.

On 2026-12-13, the [v1.2.1 release](https://github.com/privatenumber/mac-ocr/actions/runs/39052431536) built with Xcode 26.4.1 provided the reference targets. To inspect that package, run these commands in an empty directory:

```sh
npm pack mac-ocr@1.2.1
tar -xzf mac-ocr-1.2.1.tgz package/bin/mac-ocr
xcrun vtool -show-build package/bin/mac-ocr
```

The `x86_64` slice reported `minos 10.15` and `arm64` reported `minos 11.0`. With Xcode 27.2 on macOS 27.0.1, `pnpm build` followed by `xcrun vtool -show-build bin/mac-ocr` reported `minos 12.0` for both. Before changing the Xcode pin, run [the binary check](../../scripts/verify-binary.sh) and review `otool -L` for new library dependencies.

Use `--build-system swiftbuild` for both the universal build and `--show-bin-path`. With two `--arch` flags, [SwiftPM 6.3.1 defaults to the Xcode backend](https://github.com/swiftlang/swift-package-manager/blob/swift-6.3.1-RELEASE/Sources/CoreCommands/Options.swift#L549-L561), which [skips plugin targets](https://github.com/swiftlang/swift-package-manager/blob/swift-6.3.1-RELEASE/Sources/XCBuildSupport/PIFBuilder.swift#L411-L416). On Xcode 26.4.1, [npm pack failed](https://github.com/privatenumber/mac-ocr/actions/runs/49007207139/job/150737508671) with `The workspace has a reference to a missing target with GUID 'PACKAGE-TARGET:SkillPlugin@11'`. [Swift Build handles plugins](https://github.com/swiftlang/swift-package-manager/blob/swift-6.3.1-RELEASE/Sources/SwiftBuildSupport/SwiftBuildSystem.swift#L339-L356). Recheck the default backend when updating the release compiler.

Push a candidate to `verify-macos` or manually run [macOS compatibility](../../.github/workflows/compatibility.yml) to test one tarball on Intel and Apple Silicon across macOS 15 and 26. This exercises both sides of the Markdown availability check. Neither the deployment targets nor those runs prove that the executable starts on macOS 10.15 through 14.
