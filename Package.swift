// swift-tools-version: 6.0

import Darwin
import Foundation
import PackageDescription

let isXcodeToolchain: Bool = {
    let imageCount = _dyld_image_count()
    for index in 0..<imageCount {
        if let rawName = _dyld_get_image_name(index) {
            let path = String(cString: rawName)
            if path.contains(".xctoolchain/") || path.contains("/Xcode.app/") {
                return true
            }
        }
    }
    if let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"],
       devDir.contains("Xcode") {
        return true
    }
    return false
}()

let cltTestingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let formaCoreTestSwiftSettings: [SwiftSetting] = (!isXcodeToolchain && FileManager.default.fileExists(atPath: cltTestingPluginPath))
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginPath])]
    : []

let package = Package(
    name: "FORMA",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "FormaApp", targets: ["FormaApp"]),
        .executable(name: "FormaThermalHelper", targets: ["FormaThermalHelper"]),
        .library(name: "FormaCore", targets: ["FormaCore"]),
        .library(name: "FormaUI", targets: ["FormaUI"]),
        .library(name: "FormaDisplay", targets: ["FormaDisplay"]),
        .library(name: "FormaThermal", targets: ["FormaThermal"]),
        .library(name: "FormaThermalHelperCore", targets: ["FormaThermalHelperCore"]),
        .library(name: "FormaAudio", targets: ["FormaAudio"]),
        .library(name: "FormaSystem", targets: ["FormaSystem"]),
        .library(name: "FormaAutomation", targets: ["FormaAutomation"])
    ],
    targets: [
        .target(
            name: "FormaCore",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "FormaUI",
            dependencies: ["FormaCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .target(
            name: "FormaDisplay",
            dependencies: ["FormaCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "FormaThermal",
            dependencies: ["FormaCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "FormaThermalHelperCore",
            dependencies: ["FormaThermal", "FormaCore"],
            path: "Helper/FormaThermalHelper/Core",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "FormaThermalHelper",
            dependencies: ["FormaThermalHelperCore", "FormaThermal", "FormaCore"],
            path: "Helper/FormaThermalHelper/Entry",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "FormaAudio",
            dependencies: ["FormaCore"],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Security"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "FormaSystem",
            dependencies: ["FormaCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "FormaAutomation",
            dependencies: ["FormaCore"]
        ),
        .executableTarget(
            name: "FormaApp",
            dependencies: [
                "FormaCore",
                "FormaUI",
                "FormaDisplay",
                "FormaThermal",
                "FormaAudio",
                "FormaSystem",
                "FormaAutomation"
            ]
        ),
        .testTarget(
            name: "FormaCoreTests",
            dependencies: ["FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaDisplayTests",
            dependencies: ["FormaDisplay", "FormaUI", "FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaAudioTests",
            dependencies: ["FormaAudio", "FormaUI", "FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaThermalTests",
            dependencies: ["FormaThermal", "FormaThermalHelperCore", "FormaUI", "FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaSystemTests",
            dependencies: ["FormaSystem", "FormaUI", "FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaAutomationTests",
            dependencies: ["FormaAutomation", "FormaCore"],
            swiftSettings: formaCoreTestSwiftSettings
        ),
        .testTarget(
            name: "FormaUIUXTests",
            dependencies: [
                "FormaUI",
                "FormaSystem",
                "FormaThermal",
                "FormaAutomation",
                "FormaCore"
            ],
            swiftSettings: formaCoreTestSwiftSettings
        )
    ]
)
