// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "raster-webp-examples",
    platforms: [.macOS(.v13)],
    dependencies: [
        // In your own package, use the URL and a version from the README instead.
        .package(path: "..")
    ],
    targets: [
        .executableTarget(
            name: "webp-info",
            dependencies: [
                // The example only decodes, so it leaves out the encoder.
                .product(name: "RasterWebPDecoder", package: "swift-raster-webp")
            ]
        )
    ]
)
