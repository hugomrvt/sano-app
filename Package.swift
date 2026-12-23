// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sano",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        // The importable, non-UI telemetry engine. Static by default -> links into
        // both the app and the WidgetKit appex with nothing to embed/sign.
        .library(name: "SanoCore", targets: ["SanoCore"]),
        .executable(name: "sano", targets: ["SanoCLI"])
    ],
    targets: [
        // ---- Shared, importable code: Core + Providers + Services + Models ----
        .target(
            name: "SanoCore",
            path: "Sources/Sano",
            // Both targets share the parent path with disjoint `sources`; exclude the
            // app-only files so SPM doesn't flag them as unhandled in this target.
            exclude: ["Views", "Intents", "SanoApp.swift", "Sano.entitlements"],
            sources: ["Core", "Providers", "Models", "Services"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),             // providers/services read IOKit + SMC
                .linkedFramework("DiskArbitration"),   // upcoming DiskProvider: volume enumeration / SMART
                .linkedFramework("CoreWLAN"),          // detailed Wi-Fi (CWInterface): SSID/RSSI/noise/channel/PHY rate
                .linkedLibrary("sqlite3")              // HistoryStore / SQLiteSupport
                // IOReport is a PRIVATE framework — dlopen'd at runtime, never linked here.
            ]
        ),
        // ---- The menu-bar app: Views + @main App only. Stays an EXECUTABLE so
        //      `swift build` remains the canonical app build. Named "SanoApp"
        //      (NOT "Sano") so it does not collide with the Xcode `type:application`
        //      target of the same name when the package is consumed by Sano.xcodeproj:
        //      a name clash made xcodebuild's auto-generated "Sano" scheme build this
        //      bare SPM executable instead of the signed/embeddable .app bundle. ----
        .executableTarget(
            name: "SanoApp",
            dependencies: ["SanoCore"],
            path: "Sources/Sano",
            // Exclude the SanoCore-owned dirs so they don't double-compile here
            // and SPM doesn't flag them as unhandled in the app target.
            exclude: ["Core", "Providers", "Models", "Services", "Sano.entitlements"],
            resources: [.process("Intents/Localizable.xcstrings"), .process("Intents/AppShortcuts.xcstrings")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreWLAN"),          // re-declared: static SanoCore doesn't propagate system frameworks
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(name: "SanoCLI", dependencies: ["SanoCore"]),
        // The pane round-trip test also exercises the app's Shortcuts enum.
        .testTarget(
            name: "SanoCoreTests",
            dependencies: ["SanoCore", "SanoApp"],
            path: "Tests/SanoCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
