#!/bin/bash
# Сборка под подключённый iPhone, установка и запуск; печатает только ошибки и итог.
# UDID можно передать первым аргументом.
set -o pipefail
cd "$(dirname "$0")/.." || exit 1
udid=${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected|available/' | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)}
[ -n "$udid" ] || { echo "iPhone не найден"; exit 1; }
args=(-project JustCamera.xcodeproj -scheme JustCamera -destination "id=$udid")
xcodebuild "${args[@]}" -allowProvisioningUpdates build 2>&1 | xcbeautify --quiet | grep -E "❌|error|Failed|Succeeded" | head -30
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "Сборка FAILED"; exit 1; }
settings=$(xcodebuild "${args[@]}" -showBuildSettings -json 2>/dev/null | python3 -c '
import json, sys
s = next(t["buildSettings"] for t in json.load(sys.stdin) if t["target"] == "TestCamera")
print(s["CODESIGNING_FOLDER_PATH"]); print(s["PRODUCT_BUNDLE_IDENTIFIER"])')
app=$(sed -n 1p <<<"$settings"); bundle=$(sed -n 2p <<<"$settings")
[ -d "$app" ] || { echo "Не найдено приложение: $app"; exit 1; }
xcrun devicectl device install app --device "$udid" "$app" 2>&1 | grep -iE "error|installed"
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "Установка FAILED"; exit 1; }
echo "Установлено"
xcrun devicectl device process launch --device "$udid" "$bundle" 2>&1 | grep -iE "error|launched" | head -5
