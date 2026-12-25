// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "APIBalancePet",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "APIBalancePet", targets: ["APIBalancePet"]),
        .library(name: "APIBalancePetCore", targets: ["APIBalancePetCore"]),
    ],
    targets: [
        .target(name: "APIBalancePetCore", path: "APIBalancePetCore"),
        .executableTarget(name: "APIBalancePet", dependencies: ["APIBalancePetCore"], path: "APIBalancePet"),
        .testTarget(name: "APIBalancePetCoreTests", dependencies: ["APIBalancePetCore"], path: "Tests/APIBalancePetCoreTests"),
    ]
)
