#!/bin/zsh
# Renders each file's preview (the Quick Look image, DESIGN.md §6) to a PNG, without the app.
#
#   ./preview.sh file… [-s points] [-x scale] [-t ms] [-m MB] [-o folder]
#       -s  image size in points (256), -x  pixels per point (2)
#       -t  time budget in ms (2000), -m  memory budget in MB (200)
#       -o  output folder (/tmp/MeshPreview): <file name>.png and summary.md (timings)
#
# Runs the MeshPreviewTests/PreviewCommandLine test through xcodebuild (the shaders need it).
set -u
cd "${0:A:h}"
files=()
export TEST_RUNNER_MESHPREVIEW_OUT=/tmp/MeshPreview
while (( $# )); do
    case $1 in
        -s) export TEST_RUNNER_MESHPREVIEW_SIZE=$2; shift 2 ;;
        -x) export TEST_RUNNER_MESHPREVIEW_SCALE=$2; shift 2 ;;
        -t) export TEST_RUNNER_MESHPREVIEW_TIME_MS=$2; shift 2 ;;
        -m) export TEST_RUNNER_MESHPREVIEW_MEMORY_MB=$2; shift 2 ;;
        -o) export TEST_RUNNER_MESHPREVIEW_OUT=${2:A}; shift 2 ;;
        *) files+=("${1:A}"); shift ;;
    esac
done
(( ${#files} )) || { echo "usage: ./preview.sh file… [-s points] [-x scale] [-t ms] [-m MB] [-o folder]"; exit 2; }
export TEST_RUNNER_MESHPREVIEW_FILES=${(F)files}
rm -f "$TEST_RUNNER_MESHPREVIEW_OUT/summary.md"
xcodebuild test -scheme MeshKit-Package -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/MeshKitDD \
    -enableCodeCoverage NO -only-testing:MeshPreviewTests/PreviewCommandLine > /tmp/MeshPreview.log 2>&1
result=$?
grep -E "error:|recorded an issue" /tmp/MeshPreview.log
cat "$TEST_RUNNER_MESHPREVIEW_OUT/summary.md" 2>/dev/null
echo "Images in $TEST_RUNNER_MESHPREVIEW_OUT · log: /tmp/MeshPreview.log"
exit $result
