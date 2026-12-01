// swift-tools-version:6.0
import PackageDescription

// The Command Line Tools ship Swift Testing outside the default search path (full Xcode is not selected).
let cltFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

let package = Package(
    name: "SessionNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SessionNotch", targets: ["SessionNotch"]),
        .executable(name: "sessionnotch-hook", targets: ["HookClient"]),
    ],
    targets: [
        // Pure logic: wire protocol, privacy filter, session store, socket server. No UI.
        .target(name: "SessionNotchCore", path: "Sources/SessionNotchCore"),
        // The menu bar app and the notch panel.
        .executableTarget(name: "SessionNotch", dependencies: ["SessionNotchCore"], path: "Sources/SessionNotch"),
        // The hook client: reads one hook payload on stdin, sends metadata only to the socket, fails open.
        .executableTarget(name: "HookClient", dependencies: ["SessionNotchCore"], path: "Sources/HookClient"),
        // The unit and integration tests. With only the Command Line Tools, `swift test` builds a test bundle
        // but runs no Swift Testing tests (the CLT has no XCTest, and swiftpm-testing-helper finds no entry point).
        // So the tests are an executable that calls the Swift Testing entry point: `swift run SessionNotchTests`.
        .executableTarget(
            name: "SessionNotchTests", dependencies: ["SessionNotchCore"], path: "Tests/SessionNotchCoreTests",
            swiftSettings: [.unsafeFlags(["-F", cltFrameworks, "-Xfrontend", "-disable-cross-import-overlays"])],
            linkerSettings: [.unsafeFlags(["-F", cltFrameworks, "-framework", "Testing",
                                           "-Xlinker", "-rpath", "-Xlinker", cltFrameworks])]
        ),
    ],
    swiftLanguageModes: [.v5]
)
