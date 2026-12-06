# Mesh Viewer 3.0

Native macOS rebuild of the Python Mesh Viewer: CFD meshes, CAD files, simulation results. The user
describes each feature step by step; don't recreate the old app's structure.

## What to read

Always: this file. Then `DESIGN.md` (one-page index) and only the topic files and `LESSONS LEARNED.md`
sections the task needs.

| Task | Read |
| --- | --- |
| A new or changed file format, reader speed | `docs/readers.md` (checklist), or `docs/cad-cgns.md` (STEP, CGNS), `docs/cases.md` (OpenFOAM, cases, moving meshes, Nastran results, deformations); Lessons §1–3 |
| Where code lives, data in memory, threading, speed targets | `docs/architecture.md` |
| Drawing, GPU, camera, parts, edges | `docs/viewport.md`, `docs/architecture.md` §3; Lessons §4–6 |
| Any UI (inspector, sheets, Settings, toolbar) | `docs/window.md` (§8.0 UI standards) + the tool's file |
| A tool: Section / Selection, Measure / Edit, Cell Quality / Contour, units / Plot / Flow | `docs/section.md` / `docs/selection-measure.md` / `docs/edit-quality.md` / `docs/contour.md` / `docs/plot.md` / `docs/flow.md`; Lessons §7 |
| Export, screenshots, videos | `docs/export-capture.md` |
| Quick Look extensions, thumbnails, previews | `docs/quicklook.md` |
| Versions, bundle IDs, UTTypes, signing, past decisions | `docs/release.md` |
| Undo, per-file state, macOS quirks; build and test tooling | Lessons §9; Lessons §10 |

**Never read unless asked:** `Archive/` (old README, old chat logs, the stories behind the lessons,
older changelog entries, the single-file DESIGN), `Vendor/build/`, `Vendor/OpenCASCADE-headers/`,
`Vendor/*.xcframework/`, `TestFiles/`, `ChatLogs/`, build output. Read one OpenCASCADE or HDF5
header only when needed, by name. Prefer searching for the part you need over reading whole files.

## Rules

- **Never commit, push or release.** The user does that.
- **Replies short and in plain language** (the user is not a coder). Final summary about 10 lines: what is
  new, what already existed, what you couldn't test. You can't see the app's window: say what to check by eye.
  Ask before choosing anything about look or behaviour that is the user's to decide; if important
  information is missing, pause and ask. Internal structure the user doesn't see: act on your own initiative.
- **Speed first.** Never block the main thread; draw only when something changes; update in place
  instead of rebuilding. Measure hot paths before and after (`Diagnostics.io` / `.render` / `.interaction` signposts, Instruments) and give the numbers.
- **Every bug fix or optimization** adds or updates a rule in `LESSONS LEARNED.md` (one or two lines,
  with the version, e.g. `(Swift 3.0b1)`) and its story (what happened, why, the fix, the numbers) in
  `Archive/LESSONS LEARNED (stories).md`.
- **Changelog.** At the end of every step, add its line(s) to the current version in `CHANGELOG.md` (what
  the user sees, main files in parentheses, a key number; no tests or restructuring). When a version is
  released, move the previous version's entries to `Archive/CHANGELOG (older versions).md`.
- **Keep the docs current** at the end of every step: the topic file in `docs/` (architecture, measured
  numbers), and its row in `DESIGN.md` if a section is added.
- **Restructure on your own initiative.** Files under ~600 lines, one subject each; a type and its file share a name.
- **All UI follows `MeshKit/Sources/MeshUI/UIStandards.swift`** and the shared controls in `MeshUI/Components/`
  (DESIGN.md §8.0): no literal fonts, spacing or sizes in views.
- **Apple's conventions for UI**: Human Interface Guidelines, Apple Style Guide wording, SF Symbols, sheets,
  Undo, Settings, accessibility. Exception: help tags are the name and the shortcut only, e.g. `Section Plane (⌘K)`.
- **Nearly all code goes in the MeshKit package.** When a change needs the Xcode project (targets, signing,
  entitlements, file types, build settings), give the user the steps instead of editing `MeshViewer.xcodeproj`.
- **Build once at the end of a step** (during it only to check something). **Test in two levels:** after a
  change, only the suites for the code changed; at the end of a step, the full suite then the speed pass.
  - Test only what applies: a feature off for a format gets one test that it's off.
  - A failing test: the app is wrong (fix it) or the test is stale (update it). If the behaviour is the
    user's to decide, keep the test with `withKnownIssue` and ask.
  - `.speed` and `.heavy` tests run only in the speed pass, one at a time.
- Keep the project out of iCloud-synced folders. Current version: **3.0 beta 1** (`docs/release.md`).

## Commands

```sh
cd MeshKit && ./test.sh                                    # normal pass, in parallel (~17 s)
cd MeshKit && ./test.sh MeshCoreTests/DXFReaderTests ...   # only these targets, suites or tests
cd MeshKit && ./test.sh speed                              # speed pass: everything, one test at a time
```

`test.sh` uses xcodebuild (SwiftPM's command line doesn't compile `.metal`), coverage off; it prints failures
and the time; logs in `/tmp/MeshKitTests.log` and `/tmp/MeshKitSpeed.log` (timings). One test needs its
parentheses: `MeshUITests/PlaneModeTests/aFlatDXFIs2DWithoutSidebar()`. App: Xcode's `BuildProject` tool.

## Code conventions

- Swift 6 language mode, strict concurrency; macOS 27, Apple Silicon only. No Combine: async/await, `@Observable`.
- Swift Testing for unit tests, XCUIAutomation for UI tests; prefer tests that check a rule over many inputs
  (camera sweeps, pixel checks of off-screen renders, a CPU reference for GPU results).
- Mesh data: Float32, one array per attribute, page-aligned shared memory; positions relative to the model's
  center (offset in Double); measurements in Double (DESIGN.md §2).
