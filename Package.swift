// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TallyKit",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "TallyKit", targets: ["TallyKit"])],
    targets: [
        .target(name: "TallyKit"),
        .testTarget(name: "TallyKitTests", dependencies: ["TallyKit"])
    ]
)
