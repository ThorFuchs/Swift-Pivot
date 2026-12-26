// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "QuickStart",
    platforms: [.macOS(.v15)],
    dependencies: [
        // In your own package: .package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "1.0.0")
        .package(name: "Swift-Pivot", path: "../.."),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.0"),
    ],
    targets: [
        .executableTarget(name: "QuickStart", dependencies: [
            .product(name: "Pivot", package: "Swift-Pivot"), .product(name: "JSON", package: "Swift-JSON"),
        ]),
        .executableTarget(name: "evaluate", dependencies: [
            .product(name: "Pivot", package: "Swift-Pivot"), .product(name: "PivotStatistics", package: "Swift-Pivot"),
            .product(name: "JSON", package: "Swift-JSON"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
