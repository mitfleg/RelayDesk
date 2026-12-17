// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RelayDesk",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "RelayDesk", targets: ["RelayApp"])],
    targets: [
        .target(name: "RelayCore", resources: [.process("Proxy/Scripts")]),
        .executableTarget(name: "RelayApp", dependencies: ["RelayCore"],
                          resources: [.copy("Resources/RelayDesk.png")]),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayAppTests", dependencies: ["RelayApp"]),
    ]
)
