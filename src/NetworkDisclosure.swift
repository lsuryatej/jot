import Foundation

/// Every network request Jot can make, for the table in Settings → Privacy.
///
/// Built from the same URL constants the code fetches from, so the table
/// can't drift from what actually happens: change an endpoint and this
/// changes with it (and `tests/NetworkDisclosureTests.swift` notices if a
/// fetcher grows a URL this doesn't list).
struct NetworkDisclosure: Equatable, Identifiable {
    let id: String
    let feature: String
    let hosts: [String]
    let when: String
    let sends: String
    /// Nil for things that never touch the network, listed so their absence
    /// is stated rather than implied.
    let defaultOn: Bool?

    static var all: [NetworkDisclosure] {
        [
            NetworkDisclosure(
                id: "currency",
                feature: "Live currency rates",
                hosts: CurrencyRates.sources.compactMap(\.host),
                when: "At most once a day, while the setting is on",
                sends: "A plain GET for public rates. No note content.",
                defaultOn: false
            ),
            NetworkDisclosure(
                id: "updates",
                feature: "Update check",
                hosts: [UpdateChecker.releasesAPI.host].compactMap { $0 },
                when: "At most once a day, while the setting is on",
                sends: "A plain GET for the latest release tag. No note content.",
                defaultOn: true
            ),
            NetworkDisclosure(
                id: "extensions",
                feature: "Command extensions",
                hosts: [],
                when: "Never: extensions have no network access",
                sends: "Nothing",
                defaultOn: nil
            ),
            NetworkDisclosure(
                id: "applenotes",
                feature: "Apple Notes sync",
                hosts: [],
                when: "Never: talks to Notes.app on this Mac",
                sends: "Nothing over the network",
                defaultOn: nil
            ),
            NetworkDisclosure(
                id: "clipboard",
                feature: "Collect Clipboard, jot:// links",
                hosts: [],
                when: "Never: local only",
                sends: "Nothing",
                defaultOn: nil
            ),
        ]
    }

    /// Every host Jot can contact. Anything else is a bug.
    static var allHosts: Set<String> { Set(all.flatMap(\.hosts)) }
}
