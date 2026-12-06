#!/bin/zsh
# MeshKit tests (CLAUDE.md, Testing). Prints the failures only, then the time.
#
#   ./test.sh                         normal pass: every test except speed and heavy ones, in parallel
#   ./test.sh MeshUITests/Inspector…  only these targets, suites or tests (any number of them),
#                                     e.g. MeshUITests/SectionControlTests  MeshCoreTests/DXFReaderTests
#   ./test.sh speed [targets…]        speed pass: speed and heavy tests too, one test at a time,
#                                     with nothing else running (the timings are in the log)
#
# xcodebuild, not `swift test`: SwiftPM's command line doesn't compile the .metal shaders.
# Code coverage stays off: it makes parallel code 2–3× slower.
set -u
cd "${0:A:h}"
args=(-scheme MeshKit-Package -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/MeshKitDD -enableCodeCoverage NO)
log=/tmp/MeshKitTests.log
if [[ ${1:-} == speed ]]; then
    export TEST_RUNNER_MESHKIT_SPEED=1
    args+=(-parallel-testing-enabled NO)
    log=/tmp/MeshKitSpeed.log
    shift
fi
for only in "$@"; do args+=("-only-testing:$only"); done
start=$SECONDS
xcodebuild test "${args[@]}" > "$log" 2>&1
result=$?
grep -E "error:|recorded an issue|recorded a known issue|Test run with|\*\* TEST" "$log" | grep -v -e "^\*\* TEST SUCCEEDED" -e "\[Connection\]"
echo "$(( SECONDS - start )) s · log: $log"
exit $result
