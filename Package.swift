// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SwipeCleanCore", platforms: [.iOS(.v16)], products: [.library(name: "SwipeCleanCore", targets: ["SwipeCleanCore"])], targets: [.target(name: "SwipeCleanCore", path: "Sources/SwipeCleanCore"), .testTarget(name: "SwipeCleanCoreTests", dependencies: ["SwipeCleanCore"], path: "Tests/SwipeCleanCoreTests")])
