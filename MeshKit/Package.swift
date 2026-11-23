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
    ],
    targets: [
        // File readers, models, maths. No UI, no Metal.
        // Optimized in Debug too: unoptimized readers are ~25× slower, which makes the app
        // unusable with real files when run from Xcode (Lessons §10).
        .target(name: "MeshCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // C header with the structs shared by Swift and the Metal shaders.
        .target(name: "MeshShaderTypes"),
        // Metal drawing and GPU compute. Shaders compile into Bundle.module's default.metallib.
        .target(name: "MeshRender", dependencies: ["MeshCore", "MeshShaderTypes"]),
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
        // STEP reader: OpenCASCADE's triangles into a MeshModel.
        .target(name: "MeshCAD", dependencies: ["MeshCore", "MeshCADBridge"]),
        // HDF5: static C library (thread-safe build), Swift module CHDF5 from its module map.
        .binaryTarget(name: "HDF5", path: "../Vendor/HDF5.xcframework"),
        // Swift wrapper over HDF5: files, groups, attributes, datasets read into shared arrays.
        .target(name: "MeshHDF5", dependencies: ["MeshCore", "HDF5"], resources: [.copy("Resources/HDF5-LICENSE.txt")]),
        // CGNS reader. Optimized in Debug too, like MeshCore: it walks every boundary face.
        .target(name: "MeshCGNS", dependencies: ["MeshCore", "MeshHDF5"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // SwiftUI: document, window, sidebar, viewport, inspector.
        .target(name: "MeshUI", dependencies: ["MeshCore", "MeshRender", "MeshCAD", "MeshHDF5", "MeshCGNS"]),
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
        .testTarget(name: "MeshCADTests", dependencies: ["MeshCAD", "MeshCADTestSupport", "MeshTestSupport"]),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
