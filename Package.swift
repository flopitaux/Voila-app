// swift-tools-version: 6.0
import Foundation
import PackageDescription

// VOILA_APPSTORE=1 builds the Mac App Store variant (scripts/build.sh --appstore): no Sparkle,
// since the store delivers updates, and the APPSTORE compilation condition. The Sparkle package
// stays listed either way, so Package.resolved is the same for both variants.
let appStore = ProcessInfo.processInfo.environment["VOILA_APPSTORE"] == "1"

let package = Package(
    name: "Voila",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Auto-updates (download, verify, "Install and Relaunch").
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "Voila",
            dependencies: appStore ? [] : [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Voila",
            swiftSettings: [.swiftLanguageMode(.v5)] + (appStore ? [.define("APPSTORE")] : []),
            linkerSettings: appStore ? [] : [
                // Sparkle.framework is embedded in Voilà.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        )
    ]
)
