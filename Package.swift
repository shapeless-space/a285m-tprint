// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ThermalPrint",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "tprint", targets: ["tprint"]),
    ],
    targets: [
        .target(
            name: "ThermalKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOUSBHost"),
                .linkedFramework("PDFKit"),
            ]
        ),
        .executableTarget(name: "tprint", dependencies: ["ThermalKit"]),
        .testTarget(name: "ThermalKitTests", dependencies: ["ThermalKit"]),
    ]
)
