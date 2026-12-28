// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "Swift-Pivot",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
    products: [
        .library(name: "Pivot", targets: ["Pivot"]),
        .library(name: "PivotStatistics", targets: ["PivotStatistics"]),
        // Empty unless the SQLite trait is enabled. Only then does SwiftPM resolve Swift-SQLite.
        .library(name: "PivotSQLite", targets: ["PivotSQLite"]),
        // The same with the Columnar trait and Swift-Columnar.
        .library(name: "PivotColumnar", targets: ["PivotColumnar"]),
    ],
    traits: [
        .trait(name: "SQLite", description: "Evaluates definitions on tables of a SQLite database (PivotSQLite)."),
        .trait(name: "Columnar", description: "Evaluates definitions on Parquet files and tables of DuckDB (PivotColumnar)."),
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.8.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-Columnar.git", from: "0.1.0"),
    ],
    targets: [
        .target(name: "Pivot", dependencies: [.product(name: "JSON", package: "Swift-JSON")]),
        // Named methods on floating-point numbers. Pivot itself computes exactly and doesn't need them.
        .target(name: "PivotStatistics", dependencies: ["Pivot", .product(name: "JSON", package: "Swift-JSON")]),
        .target(name: "PivotSQLite", dependencies: [
            "Pivot", .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite", condition: .when(traits: ["SQLite"])),
        ]),
        .target(name: "PivotColumnar", dependencies: [
            "Pivot", .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "Columnar", package: "Swift-Columnar", condition: .when(traits: ["Columnar"])),
        ]),
        .testTarget(name: "PivotTests", dependencies: ["Pivot", .product(name: "JSON", package: "Swift-JSON")]),
        .testTarget(name: "PivotStatisticsTests", dependencies: [
            "Pivot", "PivotStatistics", .product(name: "JSON", package: "Swift-JSON"), .product(name: "JSONSchema", package: "Swift-JSON"),
        ]),
        .testTarget(name: "PivotSQLiteTests", dependencies: [
            "Pivot", "PivotSQLite", .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite", condition: .when(traits: ["SQLite"])),
        ]),
        .testTarget(name: "PivotColumnarTests", dependencies: [
            "Pivot", "PivotColumnar", .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "Columnar", package: "Swift-Columnar", condition: .when(traits: ["Columnar"])),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
