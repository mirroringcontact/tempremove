#!/bin/bash
# Сборка и юнит-тесты; печатает только ошибки и итог.
set -o pipefail
cd "$(dirname "$0")/.." || exit 1
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination "platform=iOS Simulator,name=${SIMULATOR:-iPhone 17}" -only-testing:JustCameraTests \
  test 2>&1 | xcbeautify -qq --disable-logging --disable-colored-output | tail -40
code=$?
[ $code -eq 0 ] && echo "OK" || echo "FAILED ($code)"
exit $code
