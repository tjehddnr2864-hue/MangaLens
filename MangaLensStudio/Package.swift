// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MangaLensStudio",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "MangaLensStudio", targets: ["MangaLensStudio"]),
    ],
    dependencies: [
        .package(path: "../MangaCore"),
    ],
    targets: [
        .executableTarget(
            name: "MangaLensStudio",
            dependencies: [
                .product(name: "MangaCore", package: "MangaCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MangaLensStudioTests",
            dependencies: ["MangaLensStudio"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    swiftLanguageModes: [.v5]
)
