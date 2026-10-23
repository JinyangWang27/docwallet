// swift-tools-version:5.9
// Local package wrapping the Rust core. Generated inputs (git-ignored) come from
// `scripts/build-core.sh`: DocWalletCoreFFI.xcframework and Sources/DocWalletCore/docwallet_core.swift.
import PackageDescription

let package = Package(
    name: "DocWalletCore",
    platforms: [.iOS(.v17)],
    products: [.library(name: "DocWalletCore", targets: ["DocWalletCore"])],
    targets: [
        .binaryTarget(name: "DocWalletCoreFFI", path: "DocWalletCoreFFI.xcframework"),
        .target(name: "DocWalletCore", dependencies: ["DocWalletCoreFFI"]),
    ]
)
