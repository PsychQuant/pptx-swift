// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PPTXSwift",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PPTXSwift", targets: ["PPTXSwift"]),
        .library(name: "PPTXScript", targets: ["PPTXScript"]),
        // What a script of any OPC document needs; also used by che-excel-mcp.
        .library(name: "OPCScript", targets: ["OPCScript"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.0"),
        .package(url: "https://github.com/PsychQuant/ooxml-swift.git", from: "3.7.0")
    ],
    targets: [
        .target(
            name: "PPTXSwift",
            dependencies: [
                "ZIPFoundation",
                .product(name: "OOXMLSwift", package: "ooxml-swift")
            ]
        ),
        .target(name: "OPCScript", dependencies: ["ZIPFoundation"]),
        .target(name: "PPTXScript", dependencies: ["OPCScript"]),
        .testTarget(name: "PPTXScriptTests", dependencies: ["PPTXScript", "OPCScript"]),
        .testTarget(
            name: "PPTXSwiftTests",
            dependencies: [
                "PPTXSwift",
                .product(name: "OOXMLSwift", package: "ooxml-swift"),
            ],
            resources: [.copy("Fixtures")]
        )
    ]
)
