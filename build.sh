#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p outputs
xcodebuild -project OldPad.xcodeproj -scheme OldPad -configuration Release \
  -derivedDataPath "$PWD/.build/Xcode" -destination 'platform=macOS,arch=arm64' \
  ONLY_ACTIVE_ARCH=YES -quiet build
ditto ".build/Xcode/Build/Products/Release/OldPad.app" "outputs/OldPad.app"
codesign --verify --strict --verbose=2 "outputs/OldPad.app"
echo "$PWD/outputs/OldPad.app"
