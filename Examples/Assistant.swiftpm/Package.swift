// swift-tools-version: 6.0
// An app for iPhone and iPad: open this folder in Xcode, choose a simulator or your device, press Run.
// In an app of your own, take the package from https://github.com/0123azhar/swilchain-public instead of the path.
import AppleProductTypes
import PackageDescription

let package = Package(
    name: "Assistant",
    platforms: [.iOS("17.0")],
    products: [
        .iOSApplication(name: "Assistant", targets: ["Assistant"], bundleIdentifier: "com.example.swilchain.assistant", displayVersion: "1.0", bundleVersion: "1",
                        appIcon: .placeholder(icon: .carrot), accentColor: .presetColor(.indigo), supportedDeviceFamilies: [.phone, .pad],
                        supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight]),
    ],
    dependencies: [.package(name: "swilchain-public", path: "../..")],
    targets: [
        .executableTarget(name: "Assistant", dependencies: [
            .product(name: "SwilChainAgents", package: "swilchain-public"),
            .product(name: "SwilChainCore", package: "swilchain-public"),
            .product(name: "SwilChainFoundationModels", package: "swilchain-public"),
            .product(name: "SwilChainMemory", package: "swilchain-public"),
            .product(name: "SwilChainStore", package: "swilchain-public"),
        ], path: "Sources"),
    ],
    swiftLanguageModes: [.v6]
)
