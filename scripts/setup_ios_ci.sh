#!/bin/bash
# Keep the Xcode project generator identical across the native and capture jobs.
set -euo pipefail

xcodebuild -version
test "$(xcodebuild -version)" = "$(printf 'Xcode 27.1\nBuild version 27A9275')"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = '27.1'

dir=$(mktemp -d "${RUNNER_TEMP:?}/tracy-xcodegen.XXXXXX")
cd "$dir"
curl --fail --silent --show-error --location --max-time 120 \
    https://github.com/yonaskolb/XcodeGen/releases/download/2.46.0/xcodegen.zip -o xcodegen.zip
echo "4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806  xcodegen.zip" | shasum -a 256 --check
unzip -q xcodegen.zip
"$dir/xcodegen/bin/xcodegen" version
echo "$dir/xcodegen/bin" >> "${GITHUB_PATH:?}"
