#!/bin/bash
# Tries plugins on an iPad in the simulator, for .github/workflows/live.yml:
#
#   bash tool/live/ipad.sh <folder for pictures>
#
# ipad/PluginTests.swift touches the app from outside, like a person.
set -uo pipefail
pictures=$(cd "$1" && pwd)
since() { echo "-- $1, after $((SECONDS / 60)) minutes"; }
# The largest one, it starts upright and would hide the sidebars otherwise.
id=$(xcrun simctl list devices available | grep "iPad Pro 13" | tail -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
xcrun simctl list devices available | grep "$id"
xcrun simctl boot "$id"

flutter pub get > /dev/null
flutter build ios --simulator --debug 2>&1 | tail -3
since "the app is built"

mkdir -p build/touch && cp tool/live/ipad/* build/touch/
curl -fsSLo build/touch/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
unzip -q build/touch/xcodegen.zip -d build/touch
(cd build/touch && xcodegen/bin/xcodegen --quiet)
xcodebuild build-for-testing -quiet -project build/touch/Touch.xcodeproj -scheme Touch \
  -destination "id=$id" -derivedDataPath build/touch/data 2>&1 | tail -20
since "the test is built"

xcrun simctl bootstatus "$id" -b > /dev/null
xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app || exit 1
python3 -m http.server 8124 --bind 127.0.0.1 --directory tool/live/plugin > "$pictures/server.txt" 2>&1 &
server=$!
since "it starts"
TEST_RUNNER_PICTURES="$pictures" xcodebuild test-without-building -project build/touch/Touch.xcodeproj \
  -scheme Touch -destination "id=$id" -derivedDataPath build/touch/data 2>&1 |
  tee "$pictures/touch.txt" | grep -aE --line-buffered "^(ok|FAILED|not found|keyboard|window)|error:|Test Case"
result=${PIPESTATUS[0]}
since "done"
kill $server
xcrun simctl shutdown "$id"
exit "$result"
