#!/bin/bash
# Runs app_test.dart in an iOS simulator, needs macOS with Xcode. Screenshots and logs are saved to build/ios_test.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/ios_test"
id=com.noaisu.loliSnatcher
rm -rf "$out"
mkdir -p "$out"
touch "$out/test.log"

# The first start can take minutes, so already do it while building
devices=$(xcrun simctl list devices available)
device=$(sed -n 's/^ *iPhone.*(\([0-9A-F-]\{36\}\)).*/\1/p' <<< "$devices" | tail -1)
xcrun simctl boot "$device" || true

flutter build ios --simulator --debug --target integration_test/app_test.dart --dart-define "LS_TEST_DIR=$out"

xcrun simctl bootstatus "$device" -b > /dev/null
xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app
xcrun simctl launch "$device" "$id"

shown=0
SECONDS=0
while [ $SECONDS -lt 2700 ]; do
  sleep 1
  lines=$(wc -l < "$out/test.log")
  if [ "$lines" -gt "$shown" ]; then
    new=$(sed -n "$((shown + 1)),${lines}p" "$out/test.log")
    shown=$lines
    echo "$new"
    name=$(sed -n 's/^SCREENSHOT //p' <<< "$new" | tail -1)
    if [ -n "$name" ]; then
      xcrun simctl io "$device" screenshot "$out/tmp.png" 2> /dev/null && mv "$out/tmp.png" "$out/$name.png"
    fi
    if grep -q '^FINISHED' <<< "$new"; then break; fi
  elif [ $((SECONDS % 10)) -eq 0 ]; then
    processes=$(xcrun simctl spawn "$device" launchctl list)
    if ! grep -q "$id" <<< "$processes"; then
      echo "The app has stopped"
      break
    fi
  fi
done

if ! grep -q 'All tests passed' "$out/test.log"; then
  xcrun simctl io "$device" screenshot "$out/last.png" 2> /dev/null || true
  xcrun simctl spawn "$device" log show --last 50m --style compact --predicate 'process == "Runner"' \
    > "$out/device.log" 2> /dev/null || true
  cp ~/Library/Logs/DiagnosticReports/Runner* "$out/" 2> /dev/null || true
  exit 1
fi
