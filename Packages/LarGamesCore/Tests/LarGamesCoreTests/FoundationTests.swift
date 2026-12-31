import Testing
@testable import LarGamesCore

@Suite("Foundation invariants")
struct FoundationTests {
    @Test("Host capabilities enforce macOS 15+ native and macOS 27+ Windows ARM64 requirements")
    func hostCapabilitiesGate() {
        let mac15 = HostCapabilities(macOSMajorVersion: 15, macOSMinorVersion: 0, isAppleSilicon: true)
        #expect(mac15.supportsNativeAndEmulators)
        #expect(!mac15.supportsWindowsARM64Runtime)

        let mac27 = HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 3, isAppleSilicon: true)
        #expect(mac27.supportsNativeAndEmulators)
        #expect(mac27.supportsWindowsARM64Runtime)

        let intel = HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: false)
        #expect(!intel.supportsNativeAndEmulators)
        #expect(!intel.supportsWindowsARM64Runtime)
    }
}
