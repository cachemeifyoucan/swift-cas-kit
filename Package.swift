// swift-tools-version: 6.2

import CompilerPluginSupport
import PackageDescription

/// Settings shared by every target that compiles vendored LLVM code.
let llvmCSettings: [CSetting] = [
    .define("NDEBUG", to: "1", .when(configuration: .release)),
    // The vendored x86 BLAKE3 sources are assembly-only; there is no Windows
    // assembly in the import, so fall back to the portable implementation.
    .define("BLAKE3_NO_SSE2", .when(platforms: [.windows])),
    .define("BLAKE3_NO_SSE41", .when(platforms: [.windows])),
    .define("BLAKE3_NO_AVX2", .when(platforms: [.windows])),
    .define("BLAKE3_NO_AVX512", .when(platforms: [.windows])),
]

let package = Package(
    name: "swift-cas-kit",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "CASKit", targets: ["CASKit"]),
        .library(name: "CASCore", targets: ["CASCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "602.0.0"..<"700.0.0")
    ],
    targets: [
        // MARK: CASKit

        /// The runtime and the `@CASNode` / `@CASSubNode` macros.
        .target(
            name: "CASKit",
            dependencies: ["CASCore", "CASKitMacros"]
        ),
        .macro(
            name: "CASKitMacros",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            ]
        ),
        .testTarget(
            name: "CASKitTests",
            dependencies: ["CASKit"]
        ),
        .executableTarget(
            name: "CASKitExample",
            dependencies: ["CASKit"],
            path: "Examples/CASKitExample"
        ),
        .executableTarget(
            name: "CASKitBenchmarks",
            dependencies: ["CASKit"],
            path: "Benchmarks/CASKitBenchmarks"
        ),

        // MARK: CASCore

        /// Swift API over the CAS: stores, objects, IDs, and the action cache.
        .target(
            name: "CASCore",
            dependencies: ["CCASCore"]
        ),
        /// C interface to the vendored LLVM CAS. Pure C header, so clients do
        /// not need C++ interoperability.
        .target(
            name: "CCASCore",
            dependencies: ["CASKit_LLVMCAS", "CASKit_LLVMSupport"],
            cSettings: llvmCSettings
        ),
        .testTarget(
            name: "CASCoreTests",
            dependencies: ["CASCore"]
        ),

        // MARK: Vendored LLVM

        // LLVM sources vendored from llvm-project; see the `import-llvm` plugin.
        .target(
            name: "CASKit_LLVMSupport",
            path: "ThirdParty/LLVMCAS/lib/LLVMSupport",
            exclude: [
                "Unix",
                "Windows",
                "BLAKE3/LICENSE",
                "BLAKE3/README.md",
            ],
            cSettings: llvmCSettings
        ),
        .target(
            name: "CASKit_LLVMCAS",
            dependencies: ["CASKit_LLVMSupport"],
            path: "ThirdParty/LLVMCAS/lib/LLVMCAS",
            cSettings: llvmCSettings
        ),

        .plugin(
            name: "ImportLLVM",
            capability: .command(
                intent: .custom(
                    verb: "import-llvm",
                    description: "Re-import the vendored LLVM sources from an llvm-project checkout."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "to update the vendored LLVM sources in 'ThirdParty/LLVMCAS'"
                    )
                ]
            )
        ),
    ],
    cxxLanguageStandard: .cxx17
)
