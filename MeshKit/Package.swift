// swift-tools-version: 6.4
// MeshKit: everything except the app's own SwiftUI shell. See DESIGN.md.

import PackageDescription

/// OpenCASCADE and HDF5, built by `Vendor/build-opencascade.sh` and `Vendor/build-hdf5.sh`
/// (DESIGN.md §7). OpenCASCADE's C++ headers are seen only by MeshCADBridge, HDF5's only by MeshHDF5.
let vendor = Context.packageDirectory + "/../Vendor"

let package = Package(
    name: "MeshKit",
    platforms: [.macOS(.v27)],
    products: [
        // Static libraries: linked into the app and each Quick Look extension,
        // no dyld cost at launch. See DESIGN.md §6.
        .library(name: "MeshCore", targets: ["MeshCore"]),
        .library(name: "MeshRender", targets: ["MeshRender"]),
        .library(name: "MeshUI", targets: ["MeshUI"]),
        // STEP through OpenCASCADE, a dynamic framework (LGPL: replaceable). DESIGN.md §7.
        .library(name: "MeshCAD", targets: ["MeshCAD"]),
        // HDF5 files (CGNS), through the static HDF5 C library. DESIGN.md §7.
        .library(name: "MeshHDF5", targets: ["MeshHDF5"]),
        // CGNS files: boundary surfaces of unstructured zones, through MeshHDF5. DESIGN.md §5.5.
        .library(name: "MeshCGNS", targets: ["MeshCGNS"]),
        // Small images of any file, headless, within a time and memory budget (Quick Look). DESIGN.md §6.
        .library(name: "MeshPreview", targets: ["MeshPreview"]),
    ],
    targets: [
        // File readers, models, maths. No UI, no Metal.
        // Optimized in Debug too: unoptimized readers are ~25× slower, which makes the app
        // unusable with real files when run from Xcode (Lessons §10).
        // zlib (the system's) unzips OpenFOAM's .gz files.
        .target(name: "MeshCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))],
                linkerSettings: [.linkedLibrary("z")]),
        // C header with the structs shared by Swift and the Metal shaders.
        .target(name: "MeshShaderTypes"),
        // Metal drawing and GPU compute. Shaders compile into Bundle.module's default.metallib.
        // Optimized in Debug too, like MeshCore: picking and snapping walk thousands of pixels
        // per pointer move (Measure snap 13.4 → 8.6 ms unoptimized, Lessons §6).
        .target(name: "MeshRender", dependencies: ["MeshCore", "MeshShaderTypes"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // OpenCASCADE: one dynamic framework.
        .binaryTarget(name: "OpenCASCADE", path: "../Vendor/OpenCASCADE.xcframework"),
        // Thin C++ wrapper with a small C API; Swift sees only the C header.
        // Optimized in Debug too, like MeshCore: it copies every triangle.
        .target(
            name: "MeshCADBridge",
            dependencies: ["OpenCASCADE"],
            cxxSettings: [
                .unsafeFlags(["-isystem", vendor + "/OpenCASCADE-headers"]),
                .unsafeFlags(["-O2"], .when(configuration: .debug)),
            ]),
        // STEP reader: OpenCASCADE's triangles into a MeshModel. Optimized in Debug too, like
        // MeshCore: it walks every node and triangle.
        .target(name: "MeshCAD", dependencies: ["MeshCore", "MeshCADBridge"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // HDF5: static C library (thread-safe build), Swift module CHDF5 from its module map.
        .binaryTarget(name: "HDF5", path: "../Vendor/HDF5.xcframework"),
        // Swift wrapper over HDF5: files, groups, attributes, datasets read into shared arrays.
        .target(name: "MeshHDF5", dependencies: ["MeshCore", "HDF5"], resources: [.copy("Resources/HDF5-LICENSE.txt")]),
        // CGNS reader. Optimized in Debug too, like MeshCore: it walks every boundary face.
        .target(name: "MeshCGNS", dependencies: ["MeshCore", "MeshHDF5"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Previews: a file's image read and drawn within a budget, no window (Quick Look, DESIGN.md §6).
        // Optimized in Debug too, like MeshCore: it samples every triangle of heavy STL files.
        .target(name: "MeshPreview", dependencies: ["MeshCore", "MeshRender", "MeshCAD", "MeshCGNS"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // SwiftUI: document, window, sidebar, viewport, inspector.
        .target(name: "MeshUI", dependencies: ["MeshCore", "MeshRender", "MeshCAD", "MeshHDF5", "MeshCGNS", "MeshPreview"]),
        // Generators for large test files, shared by the test targets.
        .target(name: "MeshTestSupport", dependencies: ["MeshCore"], path: "Tests/MeshTestSupport"),
        .testTarget(name: "MeshCoreTests", dependencies: ["MeshCore", "MeshTestSupport"]),
        .testTarget(name: "MeshRenderTests", dependencies: ["MeshRender", "MeshShaderTypes", "MeshTestSupport", "MeshCAD", "MeshCADTestSupport", "MeshCGNS"]),
        .testTarget(name: "MeshUITests", dependencies: ["MeshUI", "MeshCAD", "MeshCADTestSupport", "MeshTestSupport"]),
        // Writes STEP test files with OpenCASCADE (C++, for the tests only).
        .target(
            name: "MeshCADTestSupport",
            dependencies: ["OpenCASCADE"],
            path: "Tests/MeshCADTestSupport",
            cxxSettings: [.unsafeFlags(["-isystem", vendor + "/OpenCASCADE-headers"])]),
        .testTarget(name: "MeshHDF5Tests", dependencies: ["MeshHDF5", "MeshCore", "HDF5"]),
        .testTarget(name: "MeshCGNSTests", dependencies: ["MeshCGNS", "MeshHDF5", "MeshCore", "HDF5", "MeshTestSupport"]),
        .testTarget(name: "MeshPreviewTests", dependencies: ["MeshPreview", "MeshCore", "MeshRender", "MeshCADTestSupport", "MeshTestSupport"]),
        .testTarget(name: "MeshCADTests", dependencies: ["MeshCAD", "MeshCADTestSupport", "MeshTestSupport"]),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
