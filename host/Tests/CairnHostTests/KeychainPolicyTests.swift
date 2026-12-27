import Testing

/// Only synthetic environments reach the policy. Never start a worker or construct a store.
@Suite struct KeychainPolicyTests {
    let flag = "CAIRN_FUZZ_KEYCHAIN"

    @Test func offByDefault() {
        #expect(liveKeychainSkipReason([:]) == "CAIRN_FUZZ_KEYCHAIN unset")
        #expect(liveKeychainSkipReason([flag: "0"]) == "CAIRN_FUZZ_KEYCHAIN=0")
    }

    @Test(arguments: ["", "true", "yes", "01", "1 ", "2"])
    func invalidValuesStayOff(_ value: String) {
        #expect(liveKeychainSkipReason([flag: value]) == "invalid CAIRN_FUZZ_KEYCHAIN")
    }

    @Test func explicitLocalOptIn() {
        #expect(liveKeychainSkipReason([flag: "1"]) == nil)
    }

    @Test(arguments: ["", "false", "1"])
    func ciAlwaysWins(_ value: String) {
        #expect(liveKeychainSkipReason(["CI": value]) == "CI")
        #expect(liveKeychainSkipReason(["CI": value, flag: "1"]) == "CI")
    }
}
