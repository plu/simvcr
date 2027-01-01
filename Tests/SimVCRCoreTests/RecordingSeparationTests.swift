import Testing

struct RecordingSeparationTests {
  private let pad = ["SIMULATOR_MODEL_IDENTIFIER": "iPad16,3", "SIMULATOR_RUNTIME_VERSION": "26.5"]
  private let phone = ["SIMULATOR_MODEL_IDENTIFIER": "iPhone18,3", "SIMULATOR_RUNTIME_VERSION": "27.2"]

  @Test func `folders are named after the device and the major version`() {
    #expect(RecordingSeparation([]).folder(environment: pad) == nil)
    #expect(RecordingSeparation.device.folder(environment: pad) == "ipad")
    #expect(RecordingSeparation.device.folder(environment: phone) == "iphone")
    #expect(RecordingSeparation.iOSVersion.folder(environment: phone) == "ios27")
    #expect(RecordingSeparation([.iOSVersion, .device]).folder(environment: pad) == "ipad-ios26")
  }
}
