// swift-tools-version:5.10
// Renders the app's real Buddy (WatchProtocol.BuddyView) into the website's sprite sheets.
// A separate package on purpose: nothing here is part of the app or its release builds.
// Usage: scripts/render-buddy/render.sh   (see main.swift for the other modes)
import PackageDescription

let package = Package(
    name: "render-buddy",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(name: "render-buddy",
                          dependencies: [.product(name: "WatchProtocol", package: "claude-watch")]),
    ]
)
