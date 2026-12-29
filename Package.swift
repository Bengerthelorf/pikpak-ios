// swift-tools-version: 6.0
import PackageDescription

// The app compiles these same sources in its own target. SwiftPM runs them
// on a Mac or on Linux without requiring an iOS SDK or a cloud account.
var support: [Target] = [
    .systemLibrary(name: "CZlib", path: "Config/CZlib"),
]
var dependencies: [Target.Dependency] = ["CZlib", .product(name: "SwiftSoup", package: "SwiftSoup")]
#if os(Linux)
support.append(.systemLibrary(name: "CSQLite", path: "Config/CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]))
dependencies.append("CSQLite")
support.append(.target(name: "LinuxCrypto", path: "Tests/LinuxCrypto",
                       linkerSettings: [.linkedLibrary("crypto")]))
dependencies.append("LinuxCrypto")
#endif

let package = Package(
    name: "PikPakKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "PikPakKit", targets: ["PikPakKit"])],
    dependencies: [.package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.1")],
    targets: support + [
        .target(name: "PikPakKit", dependencies: dependencies, path: "PikPak/Kit"),
        .testTarget(name: "PikPakKitTests", dependencies: ["PikPakKit"], path: "Tests/PikPakKitTests"),
    ]
)
