#!/bin/sh
# Builds Weft Light.app into build/. `scripts/build-app.sh run` also
# launches it; anything after `run` is passed to the app, e.g.
# `-GraphPath ~/notes`. The engine must be built first: ../../apple/build.sh.
#
# Measured against the budgets of docs/weft-light.md:
#   WEFT_LIGHT_GRAPH=~/some/graph WEFT_LIGHT_BENCH=1 .build/release/WeftLight
set -e
cd "$(dirname "$0")/.."

swift build -c release --product WeftLight
app="build/Weft Light.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/WeftLight" "$app/Contents/MacOS/WeftLight"
cp Resources/Info.plist "$app/Contents/Info.plist"
touch "$app"

# Signed with an Apple Development identity when there is one; else ad hoc.
identity=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $2; exit }')
if [ -z "$identity" ] || ! perl -e 'alarm 60; exec @ARGV' codesign --force --sign "$identity" "$app" >/dev/null 2>&1; then
  codesign --force --sign - "$app" >/dev/null 2>&1
fi
echo "built $app"

if [ "$1" = run ]; then
  shift
  pkill -x WeftLight 2>/dev/null || true
  open "$app" --args "$@"
fi
