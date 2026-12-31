// swift-tools-version: 6.0
import PackageDescription

/// Only the helper for UI test targets. The command-line tool is built with Tuist (see Project.swift).
let package = Package(
  name: "simvcr",
  platforms: [.iOS(.v17)],
  products: [
    .library(name: "SimVCRTesting", targets: ["SimVCRTesting"]),
  ],
  targets: [
    .target(name: "SimVCRTesting", linkerSettings: [.linkedFramework("XCTest")]),
  ]
)
