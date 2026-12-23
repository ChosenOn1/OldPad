#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p outputs
xcodebuild -project OldPad.xcodeproj -scheme OldPad -configuration Release \
  -derivedDataPath "$PWD/.build/Xcode" -destination 'platform=macOS,arch=arm64' \
  -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates ONLY_ACTIVE_ARCH=YES -quiet build
app=".build/Xcode/Build/Products/Release/OldPad.app"
codesign --verify --deep --strict "$app"
ditto "$app" "outputs/OldPad.app"
codesign --verify --deep --strict --verbose=2 "outputs/OldPad.app"
echo "$PWD/outputs/OldPad.app"
