// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "Swift-Pivot",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
    products: [
        .library(name: "Pivot", targets: ["Pivot"]),
        .library(name: "PivotStatistics", targets: ["PivotStatistics"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.0"),
    ],
    targets: [
        .target(name: "Pivot", dependencies: [.product(name: "JSON", package: "Swift-JSON")]),
        // Named methods on floating-point numbers. Pivot itself computes exactly and doesn't need them.
        .target(name: "PivotStatistics", dependencies: ["Pivot", .product(name: "JSON", package: "Swift-JSON")]),
        .testTarget(name: "PivotTests", dependencies: ["Pivot", .product(name: "JSON", package: "Swift-JSON")]),
        .testTarget(name: "PivotStatisticsTests", dependencies: ["Pivot", "PivotStatistics", .product(name: "JSON", package: "Swift-JSON")]),
    ],
    swiftLanguageModes: [.v6]
)
