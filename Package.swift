// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Whiteboard",
    platforms: [.macOS(.v13)],
    targets: [
        // Pure logic, no AppKit — kept separate so it's testable without a window server.
        .target(name: "WhiteboardCore"),
        .executableTarget(
            name: "Whiteboard",
            dependencies: ["WhiteboardCore"]
        ),
        .testTarget(
            name: "WhiteboardTests",
            dependencies: ["WhiteboardCore"]
        ),
    ]
)
