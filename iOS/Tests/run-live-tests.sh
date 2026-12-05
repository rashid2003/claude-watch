#!/bin/sh
# Runs the iPhone app's live-sync logic tests on macOS (the Xcode project has no test target): the UIKit-free files in
# iOS/ClaudeRemote/Live, compiled in one module with Sources/WatchProtocol and the T0 fixture.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${TMPDIR:-/tmp}/session-watch-live-tests
rm -rf "$out"; mkdir -p "$out"
# The fixture imports the package module; here everything is one module.
sed '/^@testable import WatchProtocol/d; /^import WatchProtocol/d' "$root/Tests/WatchProtocolTests/LiveFixtures.swift" > "$out/LiveFixtures.swift"
swiftc -parse-as-library -swift-version 5 -Onone -module-name LiveTests -o "$out/live-tests" \
  "$root"/Sources/WatchProtocol/*.swift \
  "$root"/iOS/ClaudeRemote/Live/LiveCore.swift "$root"/iOS/ClaudeRemote/Live/Overlay.swift \
  "$root"/iOS/ClaudeRemote/Live/Coalescer.swift \
  "$out/LiveFixtures.swift" "$root"/iOS/Tests/LiveTests/*.swift
"$out/live-tests"
