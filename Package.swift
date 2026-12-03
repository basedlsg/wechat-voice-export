// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "wxvoice",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "wxvoice",
            path: "Sources/wxvoice"
        )
    ]
)
