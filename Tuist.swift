import ProjectDescription

/// CI builds the tool with Xcode 27 and the integration tests with both 26 and 27.
let tuist = Tuist(
  project: .tuist(compatibleXcodeVersions: [.upToNextMajor("26.0"), .upToNextMajor("27.0")])
)
