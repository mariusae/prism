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

# The GitHub App to sign in through, and the relay: Weft's, from the files
# its build reads — the local one never committed. Read here, never printed.
weft=../weft/iOS
value_in() {
  [ -f "$1" ] || return 0
  sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" | tail -1 | sed 's/[[:space:]]*$//'
}
for pair in GitHubClientID:GITHUB_CLIENT_ID GitHubClientSecret:GITHUB_CLIENT_SECRET GitHubAppSlug:GITHUB_APP_SLUG SyncRelayHost:SYNC_RELAY_HOST; do
  name=${pair#*:}
  value=$(value_in $weft/GitHub.local.xcconfig "$name")
  [ -n "$value" ] || value=$(value_in ../../../reflect-mac/iOS/GitHub.local.xcconfig "$name")
  [ -n "$value" ] || value=$(value_in $weft/GitHub.xcconfig "$name")
  /usr/libexec/PlistBuddy -c "Add :${pair%%:*} string $value" "$app/Contents/Info.plist" >/dev/null
done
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
