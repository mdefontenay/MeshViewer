# Distribution and sandbox, decisions

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

## 10. Distribution and sandbox

Developer ID signed, notarized, released on GitHub (not the App Store). Notarization needs the
**Hardened Runtime**, not the sandbox.

- **Versions:** Version is `3.0`; Build rises with every release and is never reset. The beta number
  is the Info.plist key `MVBetaNumber`: while present, About shows "3.0 beta N"; removed for the
  release (§8). Tag short form `3.0bN`. Current: **3.0 beta 1** (Build 1, `MVBetaNumber` 1).
  Release notes for users: `docs/release-notes-3.0bN.md`, written when the user asks.
- **Bundle IDs:** `com.mdefontenay.MeshViewer`, `.QuickLookPreview`, `.QuickLookThumbnail`.
- **Types we declare** (imported UTTypes without an official identifier): `com.mdefontenay.meshviewer.<format>`
  (e.g. `.ugrid`), never another organization's domain.
- **The app is not sandboxed** (Hardened Runtime on). In the sandbox it could read only the chosen
  file, which breaks `.mapbc` side files (`NSIsRelatedItemType` matches only the same name with
  another extension: `wing.lb8.ugrid` vs `wing.mapbc`), OpenFOAM `.foam` files (grant only
  themselves; a case folder grants all), CGNS external links, and per-file state and Open Recent
  (security-scoped bookmarks). The app still never writes into the user's folders (Lessons §2).
- **Quick Look extensions stay sandboxed** (§6, `docs/quicklook.md`), as will a future `CADService.xpc` (§7) with read
  access to its file. Hardened Runtime exceptions: none expected (no JIT; vendored frameworks signed with the app).

## 11. Decisions

- `MeshUI` created with the first view. Floating glass panels and a full-width toolbar instead of `NavigationSplitView` (§8).
- Scroll forward zooms out by default, free rotation by default; both in Settings ▸ Camera (§8.4).
- CAD parts drawn one by one with their transform (shapes stored once), not instanced: simpler, 289
  parts encode in 0.3 ms; revisit for assemblies with thousands of copies (3.0b1).
- Triangle files: nodes welded by exact position, 30° smoothing angle (§5.1).
- OpenCASCADE in the app, not an XPC service (§7; 3.0b1). Bundle IDs above (§10).
- App Sandbox off, Hardened Runtime on (§10).
- Positions relative to the center, Double for measurements and from the file for high-precision meshes (§2.3).
- Build number never reset; beta number in `MVBetaNumber` (§8).
- OpenFOAM decomposed cases: the case's own mesh when its results are at least as late as the
  processors', else all `processorN` folders put together (§5.10; 3.0b1). The last time step is shown.
