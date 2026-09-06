// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "IliasDownloader",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "IliasDownloader",
            path: "Sources/IliasDownloader"
        )
    ]
)