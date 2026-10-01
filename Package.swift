// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Epure",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Epure", targets: ["Epure"])],
    targets: [.executableTarget(name: "Epure")]
)
