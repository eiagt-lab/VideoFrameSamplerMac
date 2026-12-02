// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "VideoFrameSampler",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "video-frame-sampler-mcp", targets: ["SamplerMCP"])],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")
    ],
    targets: [
        .executableTarget(
            name: "SamplerMCP",
            dependencies: [.product(name: "MCP", package: "swift-sdk")],
            path: "Sources",
            exclude: [
                "VideoFrameSampler/main.swift", "VideoFrameSampler/SolidSubjectEditor.swift",
                "VideoFrameSampler/SubjectExposureEditor.swift"
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
