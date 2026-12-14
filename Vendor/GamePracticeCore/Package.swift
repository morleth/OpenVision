// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GamePracticeCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "GamePracticeCore", targets: ["GamePracticeCore"])],
    targets: [
        .target(name: "ChessKit", path: "Vendor/ChessKit"),
        .target(name: "GamePracticeCore", dependencies: ["ChessKit"]),
        .testTarget(name: "GamePracticeCoreTests", dependencies: ["GamePracticeCore", "ChessKit"])
    ],
    swiftLanguageModes: [.v5]
)
