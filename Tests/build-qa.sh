#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
cp Resources/FestivalAtlas.png Resources/FestivalBoat.png .build/
probe=".build/OldPadLaunchProbe.app"
mkdir -p "$probe/Contents/MacOS"
cat > "$probe/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>OldPadLaunchProbe</string>
<key>CFBundleIdentifier</key><string>local.oldpad.tests.probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>OldPadLaunchProbe</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
xcrun swiftc -module-cache-path "$TMPDIR/OldPadModuleCache" Tests/LaunchProbe.swift -o "$probe/Contents/MacOS/OldPadLaunchProbe"
codesign --force --sign - "$probe"
# A discoverable, independently signed copy for the custom-source integration test.
portable=".build/OldPadPortableProbe.app"
mkdir -p "$portable/Contents/MacOS"
cp "$probe/Contents/MacOS/OldPadLaunchProbe" "$portable/Contents/MacOS/OldPadLaunchProbe"
cp "$probe/Contents/Info.plist" "$portable/Contents/Info.plist"
plutil -remove LSBackgroundOnly "$portable/Contents/Info.plist"
plutil -insert LSUIElement -bool YES "$portable/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.oldpad.tests.portable "$portable/Contents/Info.plist"
codesign --force --sign - "$portable"
xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache" \
  Tests/FullScreenHost.swift -o .build/OldPadFullScreenHost
xcrun swiftc -swift-version 5 -warnings-as-errors -O -whole-module-optimization -parse-as-library \
  -target arm64-apple-macosx14.0 -module-cache-path "$TMPDIR/OldPadModuleCache" \
  -D OLDPAD_QA OldPad/*.swift Tests/WindowTestMode.swift Tests/Integration.swift Tests/PagingBenchmark.swift -o .build/OldPadQA
