// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LumeDesk",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "LumeDesk", targets: ["LumeDesk"])
    ],
    targets: [
        .executableTarget(
            name: "LumeDesk",
            path: "Sources/LumeDesk",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "LumeDeskTests",
            dependencies: ["LumeDesk"],
            path: "Tests/LumeDeskTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
