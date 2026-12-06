// swift-tools-version: 6.0
//
// MotionLab: a macOS utility that generates clearly-labelled synthetic mouse and
// keyboard events inside an explicitly selected test application.
//
// Layout
//   MotionLabCore   Models, Persistence (SQLite), Automation engine, Services, ViewModels.
//                   Pure Swift + Foundation, so it builds and is unit-tested on macOS and Linux.
//   MotionLabMac    macOS adapters: Core Graphics event posting, Accessibility focus checks,
//                   window geometry, global emergency hotkey, launch-at-login.
//   MotionLab       The SwiftUI application (App + Views).

import PackageDescription

let package = Package(
    name: "MotionLab",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MotionLab", targets: ["MotionLab"]),
        .library(name: "MotionLabCore", targets: ["MotionLabCore"]),
        .library(name: "MotionLabMac", targets: ["MotionLabMac"]),
    ],
    targets: [
        // On Linux the SQLite C API is reached through this shim module. On macOS the
        // SDK's `SQLite3` module is used instead (see SQLiteDatabase.swift).
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .target(
            name: "MotionLabCore",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "MotionLabMac",
            dependencies: ["MotionLabCore"],
            linkerSettings: [
                .linkedFramework("ApplicationServices", .when(platforms: [.macOS])),
                .linkedFramework("Carbon", .when(platforms: [.macOS])),
                .linkedFramework("ServiceManagement", .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "MotionLab",
            dependencies: ["MotionLabCore", "MotionLabMac"]
        ),
        .testTarget(
            name: "MotionLabCoreTests",
            dependencies: ["MotionLabCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
