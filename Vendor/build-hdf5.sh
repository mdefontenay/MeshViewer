#!/bin/zsh
# Builds HDF5 for Mesh Viewer: the library CGNS files are stored in (DESIGN.md §7).
#
# Output (not committed, see .gitignore):
#   Vendor/HDF5.xcframework   static libhdf5.a, arm64 macOS, with its C headers and a module map
#                             (Swift module CHDF5), imported only by MeshKit's MeshHDF5 target
#
# Only the C library: no Fortran, C++, Java, high-level library, tools, tests or examples.
# Thread-safe (one lock around every HDF5 call, so any task may call it). zlib comes from macOS
# (deflate-compressed datasets); no szip, no filter plugins.
#
# Usage: Vendor/build-hdf5.sh          (≈ 2–3 min the first time; reruns are incremental)
# Needs: Xcode, CMake, Ninja, git. Prints errors only; the full log is in Vendor/build/.

set -euo pipefail

# Pinned release. The commit is checked so a moved tag can't change the build.
HDF5_TAG="2.2.0"
HDF5_VERSION="2.2.0"
HDF5_COMMIT="49df1b4e5ca4108d56e80f06321a749da1535268"
DEPLOYMENT_TARGET="27.0"

VENDOR="${0:A:h}"
WORK="$VENDOR/build"
SOURCE="$WORK/hdf5-source"
BUILD="$WORK/hdf5-build"
INSTALL="$WORK/hdf5-install"
HEADERS="$WORK/hdf5-headers"
LOG="$WORK/build-hdf5.log"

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
    quietly git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$HDF5_TAG" \
        https://github.com/HDFGroup/hdf5.git "$SOURCE"
fi
actual_commit="$(git -C "$SOURCE" rev-parse HEAD)"
[[ "$actual_commit" == "$HDF5_COMMIT" ]] ||
    fail "HDF5 $HDF5_TAG is at commit $actual_commit, expected $HDF5_COMMIT. Delete $SOURCE to fetch it again."

# 2. Static C library, release build.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
quietly cmake -S "$SOURCE" -B "$BUILD" -G Ninja -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$(xcrun --find clang)" \
    -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_INSTALL_PREFIX="$INSTALL" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC_LIBS=ON \
    -DHDF5_ONLY_SHARED_LIBS=OFF \
    -DBUILD_TESTING=OFF \
    -DHDF5_BUILD_EXAMPLES=OFF \
    -DHDF5_BUILD_TOOLS=OFF \
    -DHDF5_BUILD_HL_LIB=OFF \
    -DHDF5_BUILD_FORTRAN=OFF \
    -DHDF5_BUILD_CPP_LIB=OFF \
    -DHDF5_BUILD_JAVA=OFF \
    -DHDF5_BUILD_DOC=OFF \
    -DHDF5_NO_PACKAGES=ON \
    -DHDF5_ENABLE_THREADSAFE=ON \
    -DHDF5_ENABLE_PARALLEL=OFF \
    -DHDF5_ENABLE_ZLIB_SUPPORT=ON \
    -DZLIB_USE_EXTERNAL=OFF \
    -DHDF5_USE_ZLIB_STATIC=OFF \
    -DHDF5_ENABLE_SZIP_SUPPORT=OFF \
    -DHDF5_ENABLE_PLUGIN_SUPPORT=OFF \
    -DHDF5_ENABLE_HDFS=OFF \
    -DHDF5_ENABLE_DEPRECATED_SYMBOLS=OFF \
    -DHDF5_ENABLE_EMBEDDED_LIBINFO=OFF
config="$(find "$BUILD" -name H5pubconf.h -print -quit)"
[[ -n "$config" ]] || fail "CMake wrote no H5pubconf.h."
grep -q "H5_HAVE_THREADSAFE 1" "$config" || fail "HDF5 was configured without thread safety."
grep -q "H5_HAVE_FILTER_DEFLATE 1" "$config" || fail "HDF5 was configured without zlib."
quietly cmake --build "$BUILD"
rm -rf "$INSTALL"
quietly cmake --install "$BUILD"

library="$INSTALL/lib/libhdf5.a"
[[ -f "$library" ]] || fail "No libhdf5.a in $INSTALL/lib."

# 3. Headers with a module map: Swift imports them as CHDF5. zlib (the system's) is linked by it.
rm -rf "$HEADERS"
mkdir -p "$HEADERS"
cp "$INSTALL"/include/*.h "$HEADERS/"
cat >"$HEADERS/module.modulemap" <<EOF
module CHDF5 [system] {
    header "hdf5.h"
    link "z"
    export *
}
EOF

# 4. XCFramework, and the license next to it (shown in the About window).
rm -rf "$VENDOR/HDF5.xcframework"
quietly xcodebuild -create-xcframework -library "$library" -headers "$HEADERS" -output "$VENDOR/HDF5.xcframework"
cp "$SOURCE/LICENSE" "$VENDOR/HDF5.xcframework/LICENSE"
# The app ships the license from MeshHDF5's resources (committed; refreshed here for a new release).
cp "$SOURCE/LICENSE" "$VENDOR/../MeshKit/Sources/MeshHDF5/Resources/HDF5-LICENSE.txt"

print "HDF5 $HDF5_VERSION: libhdf5.a $(du -sh "$library" | cut -f1) → Vendor/HDF5.xcframework"
