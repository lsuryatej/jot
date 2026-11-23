import Foundation

// The Privacy table must list exactly what the code can fetch.

func runNetworkDisclosureTests() {
    suite("the network table lists every host the code fetches from, and no others") {
        let fetched = Set(CurrencyRates.sources.compactMap(\.host) + [UpdateChecker.releasesAPI.host].compactMap { $0 })
        equal(NetworkDisclosure.allHosts, fetched, "table hosts == fetcher hosts")
        check(NetworkDisclosure.all.filter { $0.defaultOn == true }.map(\.id) == ["updates"],
              "the update check is the only request on by default")
    }

    suite("no source file reaches for a URL the table doesn't know about") {
        // A crude but effective tripwire: any new https literal in src/ has to
        // be either a fetched endpoint in the table or on this allowlist of
        // links that are only ever opened in the browser.
        let browserOnly: Set<String> = ["github.com"]
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("src")
        let files = (try? FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil)) ?? []
        var unknown: [String] = []
        let pattern = try! NSRegularExpression(pattern: #"https://([A-Za-z0-9.-]+)"#)
        for file in files where file.pathExtension == "swift" {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let host = (text as NSString).substring(with: m.range(at: 1))
                if !NetworkDisclosure.allHosts.contains(host), !browserOnly.contains(host),
                   !host.hasPrefix("example.") {
                    unknown.append("\(file.lastPathComponent): \(host)")
                }
            }
        }
        equal(unknown, [], "every https host in src/ is accounted for")
    }
}
