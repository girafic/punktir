#!/bin/bash
# Tries plugins on an iPad in the simulator, for .github/workflows/live.yml:
#
#   bash tool/live/ipad.sh <folder for pictures>
#
# First integration_test/plugin_test.dart, then ipad/PluginTests.swift touches the
# app from outside.
set -uo pipefail
pictures=$(cd "$1" && pwd)
# The largest one, it starts upright and would hide the sidebars otherwise.
id=$(xcrun simctl list devices available | grep "iPad Pro 13" | tail -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
xcrun simctl list devices available | grep "$id"
xcrun simctl boot "$id"
xcrun simctl bootstatus "$id" -b > /dev/null
failed=0
flutter pub get > /dev/null
# The test only says when it wants a picture, it does not reach the simulator.
flutter test integration_test/plugin_test.dart -d "$id" 2>&1 | while IFS= read -r line; do
  echo "$line"
  case "$line" in
    *"PICTURE "*) xcrun simctl io "$id" screenshot "$pictures/${line##*PICTURE }.png" > /dev/null 2>&1 ;;
  esac
done
[ "${PIPESTATUS[0]}" = 0 ] || failed=1

flutter build ios --simulator --debug 2>&1 | tail -3
xcrun simctl uninstall "$id" de.girafic.punktir
xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app || failed=1
command -v xcodegen > /dev/null || brew install --quiet xcodegen > /dev/null
python3 -m http.server 8124 --bind 127.0.0.1 --directory tool/live/plugin > "$pictures/server.txt" 2>&1 &
server=$!
mkdir -p build/touch && cp tool/live/ipad/* build/touch/
(cd build/touch && xcodegen --quiet)
TEST_RUNNER_PICTURES="$pictures" xcodebuild test -quiet -project build/touch/Touch.xcodeproj -scheme Touch \
  -destination "id=$id" -derivedDataPath build/touch/data > "$pictures/touch.txt" 2>&1 || failed=1
grep -aE "^(ok|FAILED|not found|keyboard|window)|error:" "$pictures/touch.txt" | head -100
kill $server
xcrun simctl shutdown "$id"
exit $failed
