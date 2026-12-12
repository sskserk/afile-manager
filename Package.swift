// swift-tools-version: 6.2
// FileManager: a native two-pane file manager for macOS.
// Pure Swift and Apple frameworks, plus one approved exception: SwiftTerm (MIT), pinned exactly,
// for the embedded terminal (constitution Principle I, spec 012).
import PackageDescription

let package = Package(
    name: "FileManager",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "FileManager", targets: ["FileManagerApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.4"),
    ],
    targets: [
        // UI-free rules and state: Foundation + Dispatch only, never AppKit. It also holds the app's
        // one string table (026): Resources/<language>.lproj, copied into the .app by scripts/bundle.sh.
        .target(name: "BrowserCore", resources: [.process("Resources")]),
        // Thin AppKit layer on top of BrowserCore.
        .executableTarget(
            name: "FileManagerApp",
            dependencies: ["BrowserCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            // 047: macOS's own mounting of network shares (an Apple framework, constitution 4.0.0 Principle III).
            linkerSettings: [.linkedFramework("NetFS")]),
        // Test-only: the local sshd, the fake ssh and the session rig, shared by both test targets (030 follow-up:
        // full SFTP test coverage). Never part of the app.
        .target(name: "SSHTestSupport", dependencies: ["BrowserCore"], path: "Tests/SSHTestSupport"),
        .testTarget(name: "BrowserCoreTests", dependencies: ["BrowserCore", "SSHTestSupport"]),
        // The AppKit layer's sheets, dialogs and menus, in-process with offscreen windows (031 follow-up).
        .testTarget(name: "FileManagerAppTests", dependencies: ["FileManagerApp", "BrowserCore", "SSHTestSupport"]),
    ]
)
