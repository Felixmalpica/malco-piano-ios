// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MalcoPiano",
    platforms: [.iOS(.v17)],
    products: [.library(name: "MalcoPiano", targets: ["MalcoPiano"])],
    dependencies: [.package(path: "Core")],
    targets: [
        .target(
            name: "MalcoPiano",
            dependencies: [.product(name: "PianoCore", package: "Core")],
            resources: [.copy("Musica")]
        ),
    ]
)
