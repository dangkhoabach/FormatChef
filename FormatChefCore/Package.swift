// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FormatChefCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FormatChefCore", targets: ["FormatChefCore"])
    ],
    dependencies: [
        // libwebp (BSD) packaged for SwiftPM; macOS can read WebP but not write it.
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0"),
    ],
    targets: [
        .target(name: "FormatChefCore", dependencies: [
            .product(name: "libwebp", package: "libwebp-Xcode"),
        ]),
        .testTarget(name: "FormatChefCoreTests", dependencies: ["FormatChefCore"]),
    ]
)
