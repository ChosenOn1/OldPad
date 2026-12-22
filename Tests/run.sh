#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
awk -f Tests/CheckDialogs.awk OldPad/**/*.swift
swiftFlags=(-swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache")
xcrun swift "${swiftFlags[@]}" Tests/IconAssetsTest.swift
xcrun swiftc "${swiftFlags[@]}" -target arm64-apple-macosx14.0 -parse-as-library -typecheck OldPad/*.swift
xcrun swiftc "${swiftFlags[@]}" OldPad/LaunchPolicy.swift Tests/LaunchPolicyTest.swift -o .build/LaunchPolicyTest
.build/LaunchPolicyTest
xcrun swiftc "${swiftFlags[@]}" OldPad/GestureDetection.swift Tests/GestureDetectionTest.swift -o .build/GestureDetectionTest
.build/GestureDetectionTest
xcrun swiftc "${swiftFlags[@]}" OldPad/AppCatalog.swift OldPad/LayoutStorage.swift OldPad/Collections.swift Tests/CatalogTest.swift -o .build/CatalogTest
.build/CatalogTest
xcrun swiftc "${swiftFlags[@]}" -D OLDPAD_QA OldPad/AppCatalog.swift OldPad/ApplicationActions.swift OldPad/FinderTrash.swift Tests/ApplicationActionsTest.swift -o .build/ApplicationActionsTest
.build/ApplicationActionsTest
xcrun swiftc "${swiftFlags[@]}" -D OLDPAD_QA OldPad/AppCatalog.swift OldPad/GroupLauncher.swift Tests/GroupLauncherTest.swift -o .build/GroupLauncherTest
.build/GroupLauncherTest
xcrun swiftc "${swiftFlags[@]}" OldPad/AppCatalog.swift OldPad/LayoutStorage.swift OldPad/Collections.swift Tests/CollectionsTest.swift -o .build/CollectionsTest
.build/CollectionsTest
xcrun swiftc "${swiftFlags[@]}" OldPad/AppCatalog.swift OldPad/LayoutStorage.swift OldPad/Collections.swift Tests/ShortcutsTest.swift -o .build/ShortcutsTest
.build/ShortcutsTest
xcrun swiftc "${swiftFlags[@]}" OldPad/AppCatalog.swift OldPad/LayoutStorage.swift OldPad/Collections.swift Tests/LayoutStorageTest.swift -o .build/LayoutStorageTest
.build/LayoutStorageTest
xcrun swiftc "${swiftFlags[@]}" OldPad/Geometry.swift Tests/GeometryTest.swift -o .build/GeometryTest
.build/GeometryTest
xcrun swiftc "${swiftFlags[@]}" OldPad/Artwork.swift Tests/IconBankTest.swift -o .build/IconBankTest
.build/IconBankTest
cat OldPad/PinchMonitor.swift Tests/PinchTest.swift | xcrun swift "${swiftFlags[@]}" -

# Real AppKit controls and local events in an offscreen, deferred window.
sources=(OldPad/*.swift)
xcrun swiftc "${swiftFlags[@]}" -whole-module-optimization -target arm64-apple-macosx14.0 -parse-as-library \
  "${(@)sources:#OldPad/App.swift}" Tests/PageInteractionTest.swift -o .build/PageInteractionTest
.build/PageInteractionTest
