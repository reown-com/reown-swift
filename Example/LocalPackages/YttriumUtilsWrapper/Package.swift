// swift-tools-version:5.5

import PackageDescription

// YttriumUtils for the Example apps only. It is kept out of the SDK's root
// Package.swift because SPM downloads every binary target of a package, and the
// Utils binary is large. The yttrium package no longer ships a YttriumUtils
// product (since 0.10.61), so the binary, its checksum and the Swift bindings
// (Sources/YttriumUtils/YttriumUtils.swift) come from the assets of a yttrium
// GitHub release. All three must come from the same release, or the app fails
// at runtime with a uniffi API checksum mismatch.
//
// Update them together with scripts/update-yttrium.sh <version>.

// Build against a local ../yttrium checkout (the one next to the repo root).
// Keep in step with `yttriumDebug` in the root Package.swift. The local
// manifest written by yttrium's scripts/set-up-local-swift-package.sh still
// has the YttriumUtils product.
let yttriumDebug = false

let yttriumUtilsVersion = "0.10.61"
let yttriumUtilsChecksum = "83389a7c864791597cf970f74e91742313a690c8b31e3a70de3e00b906256ccc"

var dependencies: [Package.Dependency] = []
var targets: [Target] = []
var wrapperDependencies: [Target.Dependency] = []

if yttriumDebug {
    dependencies.append(.package(path: "../../../../yttrium"))
    wrapperDependencies.append(.product(name: "YttriumUtils", package: "yttrium"))
} else {
    targets.append(
        .binaryTarget(
            name: "YttriumUtilsXCFramework",
            url: "https://github.com/reown-com/yttrium/releases/download/\(yttriumUtilsVersion)/libyttrium-utils.xcframework.zip",
            checksum: yttriumUtilsChecksum
        )
    )
    targets.append(
        .target(
            name: "YttriumUtils",
            dependencies: ["YttriumUtilsXCFramework"],
            path: "Sources/YttriumUtils"
        )
    )
    wrapperDependencies.append("YttriumUtils")
}

targets.append(
    .target(
        name: "YttriumUtilsWrapper",
        dependencies: wrapperDependencies,
        path: "Sources/YttriumUtilsWrapper"
    )
)

let package = Package(
    name: "YttriumUtilsWrapper",
    platforms: [
        .iOS(.v13),
        .macOS(.v11),
    ],
    products: [
        .library(
            name: "YttriumUtilsWrapper",
            targets: ["YttriumUtilsWrapper"]
        ),
    ],
    dependencies: dependencies,
    targets: targets
)
