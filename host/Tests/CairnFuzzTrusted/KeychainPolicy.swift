/// Only an explicit local opt-in may use the login Keychain. Keep invalid values out of reports.
func liveKeychainSkipReason(_ environment: [String: String]) -> String? {
    if environment["CI"] != nil { return "CI" }
    switch environment["CAIRN_FUZZ_KEYCHAIN"] {
    case "1": return nil
    case "0": return "CAIRN_FUZZ_KEYCHAIN=0"
    case nil: return "CAIRN_FUZZ_KEYCHAIN unset"
    default: return "invalid CAIRN_FUZZ_KEYCHAIN"
    }
}
