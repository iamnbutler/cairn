// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Like test/fixture, depend on this checkout even when its name is a lane.
let root = URL(fileURLWithPath: Context.packageDirectory).deletingLastPathComponent().deletingLastPathComponent()
let cairn = root.lastPathComponent.lowercased()
let lib = Context.packageDirectory + "/.cairn/lib"

let package = Package(
    name: "sheet",
    platforms: [.macOS("27.0")],
    dependencies: [.package(path: root.path)],
    targets: [
        .target(name: "CSheet", dependencies: [.product(name: "CLean", package: cairn)]),
        .executableTarget(
            name: "Sheet",
            dependencies: ["CSheet",
                           .product(name: "CLean", package: cairn),
                           .product(name: "CairnFrame", package: cairn),
                           .product(name: "CairnRender", package: cairn),
                           .product(name: "CairnHost", package: cairn),
                           .product(name: "CairnCapture", package: cairn)],
            linkerSettings: [.unsafeFlags(["-L" + lib, "-lsheet"])]),
    ]
)
