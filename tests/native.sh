#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 native/PreviewEntry.swift native/Snapshot.swift native/Settings.swift native/Panel.swift native/OpenWith.swift native/Pages.swift native/Thumbnails.swift tests/PanelTests.swift -o "$tmp/PanelTests"
"$tmp/PanelTests"
