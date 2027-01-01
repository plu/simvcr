import ProjectDescription

let version = Environment.marketingVersion.getString(default: "0.0.0")
let prefix = "com.plunien.simvcr"

func macTarget(
  _ name: String,
  product: Product,
  sources: SourceFilesList,
  scripts: [TargetScript] = [],
  dependencies: [TargetDependency],
  settings: SettingsDictionary = [:]
) -> Target {
  .target(
    name: name,
    destinations: .macOS,
    product: product,
    bundleId: "\(prefix).\(name)",
    deploymentTargets: .macOS("26.0"),
    sources: sources,
    scripts: scripts,
    dependencies: dependencies,
    settings: .settings(base: settings)
  )
}

func iOSTarget(
  _ name: String,
  product: Product,
  infoPlist: InfoPlist = .default,
  sources: SourceFilesList,
  dependencies: [TargetDependency] = [],
  settings: SettingsDictionary = [:]
) -> Target {
  .target(
    name: name,
    destinations: .iOS,
    product: product,
    bundleId: "\(prefix).\(name)",
    deploymentTargets: .iOS("17.0"),
    infoPlist: infoPlist,
    sources: sources,
    dependencies: dependencies,
    settings: .settings(base: settings)
  )
}

/// Links every object file of the packages, as SwiftPM does. Otherwise the linker leaves out files that only hold
/// protocol conformances, which SwiftNIO looks up at run time. Release builds then crash.
let linkEverything = "$(inherited) -all_load"

/// Compiles the simulator-side helper. The linker flag below embeds it in the executable.
let guestScript: TargetScript = .pre(
  path: "Guest/build.sh",
  name: "Build simvcr-guest",
  inputPaths: ["Guest/simvcr-guest.m", "Guest/build.sh"],
  outputPaths: ["$(DERIVED_FILE_DIR)/simvcr-guest"]
)

let embedGuest = "-sectcreate __DATA __simvcr_guest $(DERIVED_FILE_DIR)/simvcr-guest"

let project = Project(
  name: "SimVCR",
  options: .options(automaticSchemesOptions: .disabled, disableBundleAccessors: true),
  settings: .settings(base: [
    "SWIFT_VERSION": "6",
    "SWIFT_TREAT_WARNINGS_AS_ERRORS": "YES",
    "CODE_SIGN_IDENTITY": "-",
    "MARKETING_VERSION": .string(version),
    "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
  ]),
  targets: [
    macTarget("SimVCRCore", product: .staticFramework, sources: "Sources/SimVCRCore/**", dependencies: []),
    macTarget(
      "SimVCRProxy",
      product: .staticFramework,
      sources: "Sources/SimVCRProxy/**",
      dependencies: [
        .target(name: "SimVCRCore"),
        .external(name: "AsyncHTTPClient"),
        .external(name: "NIOCore"),
        .external(name: "NIOHTTP1"),
        .external(name: "NIOPosix"),
        .external(name: "NIOSSL"),
        .external(name: "X509"),
      ]
    ),
    macTarget(
      "simvcr",
      product: .commandLineTool,
      sources: "Sources/simvcr/**",
      scripts: [guestScript],
      dependencies: [.target(name: "SimVCRProxy"), .external(name: "ArgumentParser")],
      settings: [
        "OTHER_LDFLAGS": .string("\(linkEverything) \(embedGuest)"),
        "GENERATE_INFOPLIST_FILE": "YES",
        "CREATE_INFOPLIST_SECTION_IN_BINARY": "YES",
      ]
    ),
    macTarget(
      "simvcr-testserver",
      product: .commandLineTool,
      sources: "Sources/simvcr-testserver/**",
      dependencies: [.target(name: "SimVCRProxy")],
      settings: ["OTHER_LDFLAGS": .string(linkEverything)]
    ),
    macTarget(
      "SimVCRCoreTests",
      product: .unitTests,
      // The UI test helper only builds for iOS, but this part of it can be tested here.
      sources: ["Tests/SimVCRCoreTests/**", "Sources/SimVCRTesting/RecordingSeparation.swift"],
      dependencies: [.target(name: "SimVCRCore")]
    ),
    macTarget(
      "SimVCRProxyTests",
      product: .unitTests,
      sources: ["Tests/SimVCRProxyTests/**", "Sources/SimVCRTesting/HelperProtocol.swift"],
      dependencies: [.target(name: "SimVCRProxy")]
    ),
    iOSTarget(
      "SimVCRTesting",
      product: .staticFramework,
      sources: "Sources/SimVCRTesting/**",
      dependencies: [.xctest],
      settings: ["ENABLE_TESTING_SEARCH_PATHS": "YES"]
    ),
    iOSTarget(
      "SampleApp",
      product: .app,
      infoPlist: .extendingDefault(with: ["UILaunchScreen": [:]]),
      sources: "Integration/SampleApp/**"
    ),
    iOSTarget(
      "SampleAppUITests",
      product: .uiTests,
      sources: "Integration/SampleAppUITests/**",
      dependencies: [.target(name: "SampleApp"), .target(name: "SimVCRTesting")]
    ),
  ],
  schemes: [
    .scheme(
      name: "simvcr",
      buildAction: .buildAction(targets: ["simvcr", "simvcr-testserver"]),
      runAction: .runAction(configuration: .debug, executable: "simvcr")
    ),
    .scheme(
      name: "UnitTests",
      buildAction: .buildAction(targets: ["SimVCRCoreTests", "SimVCRProxyTests"]),
      testAction: .targets(["SimVCRCoreTests", "SimVCRProxyTests"])
    ),
    .scheme(
      name: "SampleApp",
      buildAction: .buildAction(targets: ["SampleApp", "SampleAppUITests"]),
      testAction: .targets([.testableTarget(target: "SampleAppUITests", parallelization: .enabled)])
    ),
  ],
  resourceSynthesizers: []
)
