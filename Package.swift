// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppAbacus",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "AppAbacus", targets: ["AppAbacus"])],
    targets: [
        .target(name: "AppAbacus", resources: [.process("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "AppAbacusTests", dependencies: ["AppAbacus"])
    ]
)
