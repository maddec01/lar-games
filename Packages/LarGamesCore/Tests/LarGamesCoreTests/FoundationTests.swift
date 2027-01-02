import Testing
@testable import LarGamesCore

@Suite("Foundation invariants")
struct FoundationTests {
    @Test("Host capabilities enforce macOS 26+ native and macOS 27+ Windows ARM64 requirements")
    func hostCapabilitiesGate() {
        let mac26 = HostCapabilities(macOSMajorVersion: 26, macOSMinorVersion: 0, isAppleSilicon: true)
        #expect(mac26.supportsNativeAndEmulators)
        #expect(!mac26.supportsWindowsARM64Runtime)

        let mac27 = HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 3, isAppleSilicon: true)
        #expect(mac27.supportsNativeAndEmulators)
        #expect(mac27.supportsWindowsARM64Runtime)

        let intel = HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: false)
        #expect(!intel.supportsNativeAndEmulators)
        #expect(!intel.supportsWindowsARM64Runtime)
    }
}
