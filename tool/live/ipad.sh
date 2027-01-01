#!/bin/bash
# Runs integration_test/plugin_test.dart on an iPad in the simulator, for
# .github/workflows/live.yml:
#
#   bash tool/live/ipad.sh <folder for pictures>
set -uo pipefail
pictures=$1
# The largest one, it starts upright and would hide the sidebars otherwise.
id=$(xcrun simctl list devices available | grep "iPad Pro 13" | tail -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
xcrun simctl list devices available | grep "$id"
xcrun simctl boot "$id"
xcrun simctl bootstatus "$id" -b > /dev/null
flutter pub get > /dev/null
# The test only says when it wants a picture, it does not reach the simulator.
flutter test integration_test/plugin_test.dart -d "$id" 2>&1 | while IFS= read -r line; do
  echo "$line"
  case "$line" in
    *"PICTURE "*) xcrun simctl io "$id" screenshot "$pictures/${line##*PICTURE }.png" > /dev/null 2>&1 ;;
  esac
done
result=${PIPESTATUS[0]}
xcrun simctl shutdown "$id"
exit "$result"
