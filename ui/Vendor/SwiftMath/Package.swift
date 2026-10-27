// swift-tools-version: 5.7
// SwiftMath 1.7.3 (MIT), vendored for chat math. See VENDORED.md for what differs from upstream.

import PackageDescription

let package = Package(
    name: "SwiftMath",
    defaultLocalization: "en",
    platforms: [.iOS("11.0"), .macOS("12.0")],
    products: [
        .library(name: "SwiftMath", targets: ["SwiftMath"]),
    ],
    targets: [
        .target(
            name: "SwiftMath",
            // The MIT notice ships inside the app with the code it covers.
            resources: [.copy("mathFonts.bundle"), .copy("SwiftMath-LICENSE.txt")],
            // The app is built in debug, and SwiftMath's asserts trap on malformed TeX the model
            // can write (e.g. a stray `}` in `\sqrt[`). Upstream ships them compiled out (release);
            // so does this copy, whatever the app's configuration.
            swiftSettings: [.unsafeFlags(["-assert-config", "Release"])]),
    ]
)
