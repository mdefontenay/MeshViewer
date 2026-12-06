#!/bin/zsh
# Builds OpenCASCADE for Mesh Viewer (DESIGN.md §7).
#
# Output (not committed, see .gitignore):
#   Vendor/OpenCASCADE.xcframework   one dynamic framework, arm64 macOS (LGPL: replaceable)
#   Vendor/OpenCASCADE-headers/      C++ headers, used only by MeshKit's C++ wrapper (MeshCADBridge)
#
# Only the toolkits needed to read STEP / IGES / BREP and mesh them are built: no OpenGL,
# FreeType, Draw or Tcl. OpenCASCADE is built as static libraries, then linked into a
# single dylib: one library to load at launch instead of ~20.
#
# Usage: Vendor/build-opencascade.sh          (≈ 10 min the first time; reruns are incremental)
# Needs: Xcode, CMake, Ninja, git. Prints errors only; the full log is in Vendor/build/.

set -euo pipefail

# Pinned release. The commit is checked so a moved tag can't change the build.
OCCT_TAG="V8_0_1"
OCCT_VERSION="8.0.1"
OCCT_COMMIT="b8f597c677811d1f9f4d8a97f5ae2825c0353a42"
DEPLOYMENT_TARGET="27.0"

# Reading STEP and IGES brings in everything else they need (BREP, XCAF, shape healing…).
TOOLKITS="TKDESTEP TKDEIGES TKMesh"

VENDOR="${0:A:h}"
WORK="$VENDOR/build"
SOURCE="$WORK/occt-source"
BUILD="$WORK/occt-build"
INSTALL="$WORK/occt-install"
FRAMEWORK="$WORK/framework/OpenCASCADE.framework"
LOG="$WORK/build-opencascade.log"

fail() {
    print -u2 "error: $1"
    if [[ -f "$LOG" ]]; then
        print -u2 "Last lines of $LOG:"
        tail -n 40 "$LOG" >&2
    fi
    exit 1
}

# Runs a command with its output in the log; shows the log's end if it fails.
quietly() {
    "$@" >>"$LOG" 2>&1 || fail "$1 failed."
}

for tool in cmake ninja git xcrun; do
    command -v "$tool" >/dev/null || fail "$tool is not installed."
done

# The packaging step needs xcodebuild, which the Command Line Tools don't have (Lessons §10).
developer_dir="$(xcode-select -p 2>/dev/null || true)"
if [[ "$developer_dir" != *.app/Contents/Developer ]]; then
    print -u2 "error: Terminal uses the Command Line Tools ($developer_dir), not Xcode."
    print -u2 "Switch to Xcode, then run this script again:"
    print -u2 "  sudo xcode-select --switch /path/to/Xcode.app"
    exit 1
fi

mkdir -p "$WORK"
: >"$LOG"

# 1. Sources at the pinned commit.
if [[ ! -d "$SOURCE/.git" ]]; then
    quietly git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$OCCT_TAG" \
        https://github.com/Open-Cascade-SAS/OCCT.git "$SOURCE"
fi
actual_commit="$(git -C "$SOURCE" rev-parse HEAD)"
[[ "$actual_commit" == "$OCCT_COMMIT" ]] ||
    fail "OpenCASCADE $OCCT_TAG is at commit $actual_commit, expected $OCCT_COMMIT. Delete $SOURCE to fetch it again."

# Our speed patches (Vendor/patches, Lessons §3), on clean sources every time so the build is
# always the tag plus exactly these: one allocator per thread (parallel repairs and meshing
# stalled on its reference count), edge points from malloc (meshing waited on a mutex), the
# mesher's polygon walk in arrays (a quadratic search over linked lists). Same triangles.
quietly git -C "$SOURCE" checkout --quiet -- .
for patch in "$VENDOR"/patches/occt-*.patch(N); do
    git -C "$SOURCE" apply "$patch" 2>>"$LOG" || fail "Patch ${patch:t} doesn't apply to OpenCASCADE $OCCT_TAG."
done

# 2. Static libraries, release build.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
quietly cmake -S "$SOURCE" -B "$BUILD" -G Ninja -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$(xcrun --find clang)" \
    -DCMAKE_CXX_COMPILER="$(xcrun --find clang++)" \
    -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_INSTALL_PREFIX="$INSTALL" \
    -DINSTALL_DIR_LAYOUT=Unix \
    -DBUILD_LIBRARY_TYPE=Static \
    -DBUILD_CPP_STANDARD=C++17 \
    -DBUILD_MODULE_FoundationClasses=OFF \
    -DBUILD_MODULE_ModelingData=OFF \
    -DBUILD_MODULE_ModelingAlgorithms=OFF \
    -DBUILD_MODULE_Visualization=OFF \
    -DBUILD_MODULE_ApplicationFramework=OFF \
    -DBUILD_MODULE_DataExchange=OFF \
    -DBUILD_MODULE_Draw=OFF \
    -DBUILD_ADDITIONAL_TOOLKITS="$TOOLKITS" \
    -DBUILD_RELEASE_DISABLE_EXCEPTIONS=OFF \
    -DBUILD_DOC_Overview=OFF \
    -DBUILD_DOC_RefMan=OFF \
    -DBUILD_GTEST=OFF \
    -DBUILD_RESOURCES=OFF \
    -DBUILD_USE_PCH=OFF \
    -DUSE_FREETYPE=OFF \
    -DUSE_OPENGL=OFF \
    -DUSE_GLES2=OFF \
    -DUSE_TK=OFF \
    -DUSE_TCL=OFF \
    -DUSE_XLIB=OFF \
    -DUSE_TBB=OFF \
    -DUSE_VTK=OFF \
    -DUSE_FREEIMAGE=OFF \
    -DUSE_FFMPEG=OFF \
    -DUSE_OPENVR=OFF \
    -DUSE_RAPIDJSON=OFF \
    -DUSE_DRACO=OFF \
    -DUSE_EIGEN=OFF
quietly cmake --build "$BUILD"
rm -rf "$INSTALL"
quietly cmake --install "$BUILD"

# 3. One dynamic library from all the static ones. Exceptions stay on (BUILD_RELEASE_DISABLE_EXCEPTIONS
#    above), so a broken file raises an error the wrapper catches instead of crashing.
#    Only the symbols our own C++ code calls are exported, so the linker drops everything else
#    (47.6 → 17.9 MB, loading 16 → 3 ms; Lessons §10). They're found by compiling that code
#    (MeshCADBridge, MeshCADTestSupport) at -O0 and -O2 and listing what it imports. When the
#    wrapper starts calling another OpenCASCADE function, run this script again.
libraries=("$INSTALL"/lib/libTK*.a(N))
(( ${#libraries} > 0 )) || fail "No OpenCASCADE libraries in $INSTALL/lib."
KIT="$VENDOR/../MeshKit"
OWN_CODE=("$KIT"/Sources/MeshCADBridge/*.cpp(N) "$KIT"/Tests/MeshCADTestSupport/*.cpp(N))
(( ${#OWN_CODE} > 0 )) || fail "No C++ sources in MeshKit/Sources/MeshCADBridge."
SCAN="$WORK/export-scan"
rm -rf "$SCAN"
mkdir -p "$SCAN"
for source in "${OWN_CODE[@]}"; do
    for level in O0 O2; do
        quietly xcrun clang++ -c -std=c++17 -arch arm64 -isysroot "$SDK" -mmacosx-version-min="$DEPLOYMENT_TARGET" \
            -"$level" -isystem "$INSTALL/include/opencascade" \
            -I "$KIT/Sources/MeshCADBridge" -I "$KIT/Sources/MeshCADBridge/include" -I "$KIT/Tests/MeshCADTestSupport/include" \
            "$source" -o "$SCAN/${source:t:r}-$level.o"
    done
done
# Only what OpenCASCADE defines (the rest comes from the C++ and system libraries).
xcrun nm -u "$SCAN"/*.o(N) | grep -v -e ':$' -e '^$' | sort -u >"$SCAN/imported.txt"
xcrun nm -gUj "${libraries[@]}" | grep -v -e ':$' -e '^$' | sort -u >"$SCAN/defined.txt"
comm -12 "$SCAN/imported.txt" "$SCAN/defined.txt" >"$SCAN/exports.txt"

rm -rf "$WORK/framework"
mkdir -p "$FRAMEWORK/Versions/A/Resources"
binary="$FRAMEWORK/Versions/A/OpenCASCADE"
quietly xcrun clang++ -dynamiclib -arch arm64 -isysroot "$SDK" \
    -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -install_name @rpath/OpenCASCADE.framework/Versions/A/OpenCASCADE \
    -current_version "$OCCT_VERSION" -compatibility_version "${OCCT_VERSION%.*}.0" \
    -Wl,-all_load "${libraries[@]}" \
    -Wl,-dead_strip -Wl,-exported_symbols_list,"$SCAN/exports.txt" \
    -framework AppKit -framework IOKit -lobjc \
    -o "$binary"
quietly xcrun strip -x "$binary"

# 4. Framework bundle: versioned layout, Info.plist, the license next to the code.
cp "$SOURCE/LICENSE_LGPL_21.txt" "$SOURCE/OCCT_LGPL_EXCEPTION.txt" "$FRAMEWORK/Versions/A/Resources/"
cat >"$FRAMEWORK/Versions/A/Resources/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>OpenCASCADE</string>
    <key>CFBundleIdentifier</key><string>com.mdefontenay.MeshViewer.OpenCASCADE</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>OpenCASCADE</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>$OCCT_VERSION</string>
    <key>CFBundleVersion</key><string>$OCCT_VERSION</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>$DEPLOYMENT_TARGET</string>
</dict>
</plist>
EOF
ln -s A "$FRAMEWORK/Versions/Current"
ln -s Versions/Current/OpenCASCADE "$FRAMEWORK/OpenCASCADE"
ln -s Versions/Current/Resources "$FRAMEWORK/Resources"

# 5. XCFramework, and the headers for the wrapper.
rm -rf "$VENDOR/OpenCASCADE.xcframework" "$VENDOR/OpenCASCADE-headers"
quietly xcodebuild -create-xcframework -framework "$FRAMEWORK" -output "$VENDOR/OpenCASCADE.xcframework"
cp -R "$INSTALL/include/opencascade" "$VENDOR/OpenCASCADE-headers"

print "OpenCASCADE $OCCT_VERSION: $(du -sh "$binary" | cut -f1) → Vendor/OpenCASCADE.xcframework"
