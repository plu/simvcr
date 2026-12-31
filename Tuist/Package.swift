// swift-tools-version: 6.0
import PackageDescription

#if TUIST
  import ProjectDescription

  let packageSettings = PackageSettings(
    // swift-asn1 treats warnings as errors. Tuist suppresses the warnings of packages, and the compiler rejects
    // the two together.
    targetSettings: ["SwiftASN1": .settings(base: ["SWIFT_SUPPRESS_WARNINGS": "NO"])]
  )
#endif

let package = Package(
  name: "SimVCRDependencies",
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
    .package(url: "https://github.com/apple/swift-certificates", from: "1.23.1"),
    .package(url: "https://github.com/apple/swift-nio", from: "2.106.1"),
    .package(url: "https://github.com/apple/swift-nio-ssl", from: "2.39.1"),
    .package(url: "https://github.com/swift-server/async-http-client", from: "1.37.1"),
  ]
)
