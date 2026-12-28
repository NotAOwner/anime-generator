// swift-tools-version: 5.10
// Anime Generator — native macOS image generator for the WAI model family (no Electron, no ComfyUI).

import Foundation
import PackageDescription

let package = Package(
    name: "mlx-gen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WaiMLX", targets: ["WaiMLX"]),
        .library(name: "WaiRemote", targets: ["WaiRemote"]),
        .executable(name: "mlxgen-cli", targets: ["mlxgen-cli"]),
        .executable(name: "MLXGen", targets: ["MLXGen"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.0")),
    ],
    targets: [
        // Both pipelines in MLX: WAI-illustrious SDXL (WaiSDXL) and WAI-ANIMA (WaiAnima). SDXL model code (Clip, UNet, VAE, Tokenizer, Image, Configuration) is
        // Apple's mlx-swift-examples StableDiffusion library (MIT, see THIRD_PARTY_LICENSE_*).
        .target(
            name: "WaiMLX",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
            ],
            resources: [.copy("Resources")]
        ),
        // Generating on another Mac: WebSocket protocol, server, client, Bonjour discovery (Network.framework).
        .target(name: "WaiRemote"),
        .executableTarget(name: "mlxgen-cli", dependencies: ["WaiMLX", "WaiRemote"]),
        .executableTarget(name: "MLXGen", dependencies: ["WaiMLX", "WaiRemote"]),
    ]
)
