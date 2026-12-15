// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EchoPoint",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "EchoPoint", targets: ["EchoPoint"]),
        .library(name: "SonarCore", targets: ["SonarCore"]),
    ],
    targets: [
        .target(
            name: "SonarCore",
            swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]
        ),
        .executableTarget(
            name: "EchoPoint",
            dependencies: ["SonarCore"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", "Resources/Info.plist"]),
            ]
        ),
        .testTarget(name: "SonarCoreTests", dependencies: ["SonarCore"]),
    ],
    swiftLanguageModes: [.v5]
)
