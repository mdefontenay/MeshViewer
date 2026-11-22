# Mesh Viewer 3.0

Native macOS rebuild of the Python Mesh Viewer: CFD meshes, CAD files, simulation results.
`OLD README.md` describes what the old app did; the user describes each feature step by step.
Don't recreate the old app's structure.

Read first: `DESIGN.md` (architecture), `LESSONS LEARNED.md` (rules learned the hard way).
Read only the DESIGN.md and LESSONS LEARNED.md sections the task needs.

## Rules

- **Never commit, push or release.** The user does that.
- **Replies short and in plain language.** Say what is new and what was already there.
- **Speed first.**
  - Never block the main thread.
  - Draw only when something changes.
  - Update in place instead of rebuilding.
  - Measure before and after changes on hot paths (`Diagnostics` signposts, Instruments) and give the numbers.
- **Every bug fix or optimization** adds or updates an entry in `LESSONS LEARNED.md`:
  what happened, why, the fix, the numbers, tagged with the version, e.g. `(Swift 3.0b1)`.
- **Changelog.** At the end of every step, add its line(s) to the current version in `CHANGELOG.md`
  (what the user sees, main files in parentheses, a key number; no tests or restructuring).
  When a beta is released, the user asks for its release notes for users (`docs/release-notes-3.0b1.md`).
- **Restructure on your own initiative.** Files under ~600 lines, one subject each.
  Keep `DESIGN.md` up to date.
- **Follow Apple's conventions for UI**: Human Interface Guidelines, Apple Style Guide wording,
  SF Symbols, sheets, Undo, Settings, accessibility.
  One exception: hover text (help tags) is the name and the shortcut only, e.g. `Section Plane (⌘K)`.
- **Nearly all code goes in the MeshKit package.** When a change needs the Xcode project itself
  (targets, signing, entitlements, file types, build settings), give the user the steps
  instead of editing `MeshViewer.xcodeproj`.
- **Save tokens.**
  - Never search or read `Vendor/build/`, `Vendor/OpenCASCADE-headers/`, `Vendor/*.xcframework/`,
    `TestFiles/` or any build output. Read a specific OpenCASCADE or HDF5 header only when needed, by name.
  - Read whole files only when needed; prefer searching for the part you need.
- **Build after each change; test in two levels** (commands below).
  - After a change, run only the tests for the code you changed, quietly (failures only).
  - Run the full suite, then the speed pass, once at the end of a step, before the summary.
  - Speed tests (`.speed` trait, MeshTestSupport) are skipped in the normal run; they run only in
    the speed pass, serially, so nothing else runs beside them.
- **Versions:** Version is `3.0`. Build rises with every release and is never reset across versions.
  The beta number is the Info.plist key `MVBetaNumber`; while it's present the About window shows
  "3.0 beta N", and it's removed for the release (DESIGN.md §8). Short form for tags: `3.0bN`.
  Current: **3.0 beta 1** (Build 1, `MVBetaNumber` 1).
- **Bundle IDs:** `com.mdefontenay.MeshViewer`, `.QuickLookPreview`, `.QuickLookThumbnail`.
- **Types we declare** (imported UTTypes without an official identifier) use our own domain:
  `com.mdefontenay.meshviewer.<format>`, e.g. `com.mdefontenay.meshviewer.ugrid`. Never another organization's.
- **Distribution:** Developer ID + notarization, released on GitHub; not the App Store.
  The app is not sandboxed (Hardened Runtime on); the Quick Look extensions are.
- Keep the project out of iCloud-synced folders (Desktop, Documents).
- If important information is missing, pause and ask. For internal structure that the user
  doesn't see, act on your own initiative when it makes the code clearer or faster.

## Layout

| Path | What |
| --- | --- |
| `MeshViewer/` | App target: only the `App` struct and Xcode-specific glue |
| `MeshKit/Sources/MeshCore` | File readers, models, maths. No UI, no Metal |
| `MeshKit/Sources/MeshRender` | Metal: drawing and GPU compute, shaders in `Shaders/` |
| `MeshKit/Sources/MeshShaderTypes` | C header of structs shared by Swift and the shaders |
| `MeshKit/Sources/MeshUI` | SwiftUI: document, window, sidebar, viewport, inspector |
| `MeshKit/Sources/MeshCAD` | STEP files (Swift): open, mesh at a level, build the model |
| `MeshKit/Sources/MeshCADBridge` | Thin C++ wrapper over OpenCASCADE with a small C API |
| `MeshKit/Sources/MeshHDF5` | Swift wrapper over the HDF5 C library (for CGNS) |
| `MeshKit/Sources/MeshCGNS` | CGNS reader (boundary surfaces), on MeshHDF5 |
| `Vendor/` | `build-opencascade.sh`, `build-hdf5.sh`; their output (`*.xcframework`, headers) isn't committed |
| `MeshKit/Tests/*` | Swift Testing tests, one target per module |
| `MeshKit/Tests/MeshTestSupport` | Generators for large test files (not a product) |

## Commands

Package tests (use xcodebuild, not `swift test`: SwiftPM's command line doesn't compile `.metal` files):

```sh
cd MeshKit && xcodebuild test -scheme MeshKit-Package -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/MeshKitDD -quiet
```

Speed pass (the whole suite one test at a time, speed tests included):

```sh
cd MeshKit && TEST_RUNNER_MESHKIT_SPEED=1 xcodebuild test -scheme MeshKit-Package -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/MeshKitDD -parallel-testing-enabled NO
```

App: build with the Xcode `BuildProject` tool.
Shaders need Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`, already installed).

## Code conventions

- Swift 6 language mode, strict concurrency. macOS 27, Apple Silicon only.
- Swift Testing (`import Testing`, `@Test`, `#expect`) for unit tests; XCUIAutomation for UI tests.
- Mesh data: Float32, one array per attribute, in page-aligned shared memory (DESIGN.md §2).
  Positions relative to the model's center (offset in Double); measurements in Double.
- No Combine. Use async/await and `@Observable`.
- Measure with `Diagnostics.io` / `.render` / `.interaction` signposts (MeshCore).
