// swift-tools-version: 6.0
// Cove Music - a music island for the Mac's menu bar, plus optional mods.
//
// Swift 6 language mode is the default for tools-version 6.0, which means
// complete strict-concurrency checking is enforced for every target.
//
// Mods live in Mods/<Name>/ and are only part of the build when asked for:
//
//     swift build                            # Cove Music alone
//     COVE_MODS=shelf,timer swift build      # with the Shelf and Timer mods
//     COVE_MODS=all swift test               # everything, every test
//
// `./build_app.sh --with shelf,timer` sets this for you. A mod that isn't
// listed isn't compiled at all, so `main.swift` can't import it and the
// app carries none of its code.

import Foundation
import PackageDescription

/// Mods in this checkout: every directory under Mods/ laid out as
/// Mods/<Name>/Sources/CoveMod<Name>. The bundled ones keep a fixed order
/// (it's the order their buttons and chips appear in); any others follow
/// alphabetically.
let knownMods: [String] = {
    let bundled = ["Monitor", "Shelf", "Alerts", "Timer", "Calendar"]
    let root = URL(fileURLWithPath: Context.packageDirectory).appendingPathComponent("Mods")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    let found = Set(
        names.filter { name in
            var isDirectory: ObjCBool = false
            let sources = root.appendingPathComponent(name).appendingPathComponent("Sources/CoveMod\(name)").path
            return FileManager.default.fileExists(atPath: sources, isDirectory: &isDirectory) && isDirectory.boolValue
        })
    return bundled.filter(found.contains) + found.subtracting(bundled).sorted()
}()

let requestedMods: [String] = {
    let raw = (Context.environment["COVE_MODS"] ?? "").lowercased()
    let names = raw.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
    if names.contains("all") { return knownMods }
    return knownMods.filter { names.contains($0.lowercased()) }
}()

var targets: [Target] = [
    // Tiny C shim exposing acquire/release atomics (clang __atomic builtins)
    // and a few Mach macros that Swift cannot import directly.
    .target(
        name: "CCove",
        path: "Sources/CCove"
    ),

    // Platform-light core: lock-free ring buffer, vDSP FFT, state machine,
    // island geometry, lyrics, audio-source policy.
    .target(
        name: "CoveCore",
        dependencies: ["CCove"],
        path: "Sources/CoveCore",
        linkerSettings: [
            .linkedFramework("Accelerate", .when(platforms: [.macOS]))
        ]
    ),

    // AppKit / SwiftUI / Core Audio application layer, and the Island Kit
    // API the mods build on (App/ModKit.swift).
    .target(
        name: "CoveKit",
        dependencies: ["CoveCore"],
        path: "Sources/CoveKit",
        linkerSettings: [
            .linkedFramework("AppKit"),
            .linkedFramework("SwiftUI"),
            .linkedFramework("ScreenCaptureKit"),
            .linkedFramework("CoreMedia"),
            .linkedFramework("ServiceManagement"),
            .linkedFramework("Carbon"),
            .linkedFramework("Metal"),
            .linkedFramework("MetalKit"),
            .linkedFramework("CoreAudio"),
            .linkedFramework("IOKit"),
        ]
    ),

    // Thin executable entry point (main.swift), plus the chosen mods.
    .executableTarget(
        name: "Cove",
        dependencies: ["CoveKit"] + requestedMods.map { Target.Dependency.byName(name: "CoveMod\($0)") },
        path: "Sources/Cove"
    ),

    .testTarget(
        name: "CoveTests",
        dependencies: ["CCove", "CoveCore", "CoveKit"],
        path: "Tests/CoveTests"
    ),
]

func exists(_ path: String) -> Bool {
    FileManager.default.fileExists(
        atPath: URL(fileURLWithPath: Context.packageDirectory).appendingPathComponent(path).path)
}

for mod in requestedMods {
    // The mod's pure logic, testable anywhere (optional).
    let corePath = "Mods/\(mod)/Sources/CoveMod\(mod)Core"
    let hasCore = exists(corePath)
    if hasCore {
        targets.append(
            .target(
                name: "CoveMod\(mod)Core",
                dependencies: ["CCove", "CoveCore"],
                path: corePath
            ))
    }
    // Its island views and services, built on CoveKit.
    targets.append(
        .target(
            name: "CoveMod\(mod)",
            dependencies: ["CoveCore", "CoveKit"] + (hasCore ? [.target(name: "CoveMod\(mod)Core")] : []),
            path: "Mods/\(mod)/Sources/CoveMod\(mod)"
        ))
    let testsPath = "Mods/\(mod)/Tests/CoveMod\(mod)Tests"
    if exists(testsPath) {
        targets.append(
            .testTarget(
                name: "CoveMod\(mod)Tests",
                dependencies: ["CCove", "CoveCore"] + (hasCore ? [.target(name: "CoveMod\(mod)Core")] : []),
                path: testsPath
            ))
    }
}

let package = Package(
    name: "Cove",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Cove", targets: ["Cove"]),
        .library(name: "CoveCore", targets: ["CoveCore"]),
        .library(name: "CoveKit", targets: ["CoveKit"]),
    ],
    targets: targets,
    swiftLanguageModes: [.v6]
)
