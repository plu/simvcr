import ProjectDescription

/// CI builds the tool with Xcode 27 and the integration tests with both 26 and 27.
let tuist = Tuist(
  // The Tuist server has the shared binary cache and the list of passed tests.
  fullHandle: "plu/simvcr",
  project: .tuist(
    compatibleXcodeVersions: [.upToNextMajor("26.0"), .upToNextMajor("27.0")],
    // Without a login everything is built from source. Otherwise, a fresh clone would need a Tuist account.
    generationOptions: .options(optionalAuthentication: true),
    // Only the packages come from the cache. simvcr's own code is always compiled.
    cacheOptions: .options(profiles: .profiles(default: .onlyExternal))
  )
)
