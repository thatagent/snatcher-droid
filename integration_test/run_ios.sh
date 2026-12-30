#!/bin/bash
# Runs app_test.dart in an iOS simulator, needs macOS with Xcode. Screenshots and logs are saved to build/ios_test.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/ios_test"
id=com.noaisu.loliSnatcher
mkdir -p "$out"
: > "$out/test.log"

flutter build ios --simulator --debug --target integration_test/app_test.dart

device=$(xcrun simctl list devices available | sed -n 's/^ *iPhone.*(\([0-9A-F-]\{36\}\)).*/\1/p' | tail -1)
xcrun simctl boot "$device" || true
xcrun simctl bootstatus "$device" -b | tail -1
xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app
SIMCTL_CHILD_LS_TEST_LOG="$out/test.log" xcrun simctl launch \
  --stdout="$out/stdout.log" --stderr="$out/stderr.log" "$device" "$id"

shown=0
for _ in $(seq 900); do
  sleep 1
  lines=$(wc -l < "$out/test.log")
  if [ "$lines" -gt "$shown" ]; then
    new=$(sed -n "$((shown + 1)),${lines}p" "$out/test.log")
    shown=$lines
    echo "$new"
    name=$(sed -n 's/^SCREENSHOT //p' <<< "$new" | tail -1)
    if [ -n "$name" ]; then xcrun simctl io "$device" screenshot "$out/$name.png" 2> /dev/null; fi
    if grep -q '^FINISHED' <<< "$new"; then break; fi
  fi
  if ! xcrun simctl spawn "$device" launchctl list | grep -q "$id"; then
    echo "The app has stopped"
    break
  fi
done

xcrun simctl io "$device" screenshot "$out/last.png" 2> /dev/null || true
cp ~/Library/Logs/DiagnosticReports/Runner* "$out/" 2> /dev/null || true
grep -q 'All tests passed' "$out/test.log"
