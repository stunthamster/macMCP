// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacMCP",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", .upToNextMinor(from: "0.12.1")),
    ],
    targets: [
        .executableTarget(
            name: "MacMCP",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk"),
            ],
            path: "Sources/MacMCP",
            linkerSettings: [
                .linkedFramework("EventKit"),
                // Embed Support/Info.plist in the binary (__TEXT,__info_plist) so macOS has a bundle
                // identifier and the privacy usage strings for the Reminders/Calendar/Mail prompts.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "Support/Info.plist",
                ]),
            ]
        ),
        .testTarget(
            name: "MacMCPTests",
            dependencies: ["MacMCP"],
            path: "Tests/MacMCPTests"
        ),
    ]
)
