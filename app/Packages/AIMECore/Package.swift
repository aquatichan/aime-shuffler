// swift-tools-version:6.0
import PackageDescription

// Platform-independent logic for AIME Shuffler. Builds and tests on Linux too,
// so nothing here may import SwiftUI, UIKit, AppKit, WebKit or PencilKit.
let package = Package(
    name: "AIMECore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "AIMECore", targets: ["AIMECore"])],
    targets: [
        .target(name: "AIMECore"),
        .testTarget(name: "AIMECoreTests", dependencies: ["AIMECore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
