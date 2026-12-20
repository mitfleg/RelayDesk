// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RelayDesk",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "RelayDesk", targets: ["RelayApp"])],
    targets: [
        .target(name: "RelayCore", resources: [.process("Proxy/Scripts")]),
        .binaryTarget(name: "Sparkle",
                      url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
                      checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"),
        .executableTarget(name: "RelayApp", dependencies: ["RelayCore", "Sparkle"],
                          resources: [.copy("Resources/RelayDesk.png")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayAppTests", dependencies: ["RelayApp"]),
    ]
)
