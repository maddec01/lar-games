import Foundation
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

    @Test("Local app paths keep SQLite, recovery, and ephemeral directories isolated under root")
    func appPathsLayout() {
        let root = URL(fileURLWithPath: "/tmp/lar-games-test-root", isDirectory: true)
        let paths = LarGamesPaths(applicationSupportRoot: root)

        #expect(paths.databaseURL.path == "/tmp/lar-games-test-root/library.sqlite")
        #expect(paths.runtimesDirectory.path == "/tmp/lar-games-test-root/Runtimes")
        #expect(paths.restoreRecoveryDirectory.path == "/tmp/lar-games-test-root/RestoreRecovery")
        #expect(paths.ephemeralRunDirectory.path == "/tmp/lar-games-test-root/RunTmp")
        #expect(paths.steamSessionDirectory.path == "/tmp/lar-games-test-root/SteamSession")
    }

    @Test("DisplayPolicy round-trips through JSON")
    func displayPolicyCodable() throws {
        for policy in DisplayPolicy.allCases {
            let data = try JSONEncoder().encode(policy)
            let decoded = try JSONDecoder().decode(DisplayPolicy.self, from: data)
            #expect(decoded == policy)
            #expect(!policy.title.isEmpty)
            #expect(!policy.subtitle.isEmpty)
        }
    }
}
