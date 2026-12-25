// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "raster-webp-benchmarks",
    // package-benchmark requires macOS 15 since a release after 1.39.0.
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/ordo-one/package-benchmark", exact: "1.39.0"),
    ],
    targets: [
        .executableTarget(
            name: "ContainerBenchmarks",
            dependencies: [
                .product(name: "Benchmark", package: "package-benchmark"),
                .product(name: "RasterWebP", package: "swift-raster-webp"),
            ],
            path: "Benchmarks/ContainerBenchmarks",
            plugins: [
                .plugin(name: "BenchmarkPlugin", package: "package-benchmark")
            ]
        )
    ]
)
