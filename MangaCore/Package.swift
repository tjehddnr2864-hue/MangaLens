// swift-tools-version: 6.2
import PackageDescription

// ONNX Runtime은 저장소에 넣지 않고 ../vendor에 둔다. (README.md 참고)
let runtime = Context.packageDirectory + "/../vendor/onnxruntime"

let package = Package(
    name: "MangaCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "MangaCore", targets: ["MangaCore"])],
    targets: [
        .target(
            name: "CDetector",
            cSettings: [.unsafeFlags(["-I", runtime + "/include"])],
            linkerSettings: [.unsafeFlags(["-L", runtime + "/lib", "-lonnxruntime", "-Xlinker", "-rpath", "-Xlinker", runtime + "/lib"])]
        ),
        .target(name: "MangaCore", dependencies: ["CDetector"]),
        .executableTarget(name: "mangacli", dependencies: ["MangaCore"]),
        .testTarget(name: "MangaCoreTests", dependencies: ["MangaCore"]),
    ],
    swiftLanguageModes: [.v5]
)
