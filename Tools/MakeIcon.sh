#!/bin/zsh
# Precompile once when the artwork changes. Normal builds need no Icon Composer session.
set -euo pipefail
cd "${0:A:h}/.."
out="$(mktemp -d "${TMPDIR:-/tmp}/OldPadIcons.XXXXXXXX")"
trap 'rm -rf "$out"' EXIT
xcrun actool "$PWD/Resources/OldPad.icon" --compile "$out" --app-icon OldPad \
    --output-format human-readable-text --notices --warnings \
    --output-partial-info-plist "$out/icons.plist" --target-device mac \
    --minimum-deployment-target 14.0 --platform macosx
test -s "$out/Assets.car"
swift Tools/MakeIcon.swift
mv "$out/Assets.car" Resources/Assets.car
xcrun swift Tests/IconAssetsTest.swift
