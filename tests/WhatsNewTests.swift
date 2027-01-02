import Foundation

func runWhatsNewTests() {
    let items = WhatsNew.releases["1.7"].map { [WhatsNew.Release(version: "1.7", items: $0)] }

    suite("WhatsNew: when the window shows") {
        check(items?.isEmpty == false, "1.7 has release notes")
        equal(WhatsNew.toShow(appVersion: "1.7.0", lastSeen: nil, notesExistedAtLaunch: true), items,
              "updating from 1.6 or older (notes exist, nothing recorded) shows it")
        equal(WhatsNew.toShow(appVersion: "1.7.0", lastSeen: nil, notesExistedAtLaunch: false), nil,
              "a fresh install doesn't")
        equal(WhatsNew.toShow(appVersion: "1.7.0", lastSeen: "1.7", notesExistedAtLaunch: true), nil,
              "already seen for 1.7")
        equal(WhatsNew.toShow(appVersion: "1.7.2", lastSeen: "1.7", notesExistedAtLaunch: true), nil,
              "a patch release doesn't show it again")
        equal(WhatsNew.toShow(appVersion: "1.7.0", lastSeen: "1.6", notesExistedAtLaunch: true), items,
              "an older recorded version shows it")
        equal(WhatsNew.toShow(appVersion: "1.9.0", lastSeen: "1.7", notesExistedAtLaunch: true), nil,
              "a feature version with no notes shows nothing")
        equal(WhatsNew.toShow(appVersion: "garbage", lastSeen: nil, notesExistedAtLaunch: true), nil,
              "an unreadable version shows nothing")
    }

    suite("WhatsNew: a release that was skipped is shown too") {
        func versions(_ app: String, _ lastSeen: String?) -> [String]? {
            WhatsNew.toShow(appVersion: app, lastSeen: lastSeen, notesExistedAtLaunch: true)?.map(\.version)
        }
        equal(versions("2.1.0", "2.0"), ["2.1"], "only the new one after 2.0")
        equal(versions("2.1.0", "1.7"), ["2.1", "2.0"], "2.0 as well when coming from 1.7, newest first")
        equal(versions("2.1.0", nil), ["2.1", "2.0", "1.7"], "everything from before there was a window")
        equal(versions("2.0.0", "1.7"), ["2.0"], "never one newer than the app")
        equal(versions("2.1.1", "2.1"), nil, "nothing for a patch")
    }

    suite("WhatsNew: versions") {
        equal(WhatsNew.featureVersion(of: "1.7.0"), "1.7", "major.minor of a full version")
        equal(WhatsNew.featureVersion(of: "1.7"), "1.7", "already major.minor")
        equal(WhatsNew.featureVersion(of: "1"), nil, "too short")
        check(WhatsNew.isNewer("1.10", than: "1.9"), "numeric, not alphabetical")
        check(!WhatsNew.isNewer("1.7", than: "1.7"), "equal is not newer")
        check(!WhatsNew.isNewer("1.6", than: "1.7"), "older is not newer")
    }

    suite("WhatsNew: consume records the decision once") {
        let suiteName = "jot.whatsnew.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let saved = WhatsNew.notesExistedAtLaunch
        defer { WhatsNew.notesExistedAtLaunch = saved }

        WhatsNew.notesExistedAtLaunch = true
        equal(WhatsNew.consume(defaults: defaults, appVersion: "1.7.0"), items, "first launch after the update")
        equal(defaults.string(forKey: WhatsNew.lastSeenKey), "1.7", "recorded")
        equal(WhatsNew.consume(defaults: defaults, appVersion: "1.7.0"), nil, "second launch: not again")

        defaults.removeObject(forKey: WhatsNew.lastSeenKey)
        WhatsNew.notesExistedAtLaunch = false
        equal(WhatsNew.consume(defaults: defaults, appVersion: "1.7.0"), nil, "fresh install: nothing")
        equal(defaults.string(forKey: WhatsNew.lastSeenKey), "1.7", "but recorded, so 1.7.1 stays quiet too")

        defaults.set("1.8", forKey: WhatsNew.lastSeenKey)
        _ = WhatsNew.consume(defaults: defaults, appVersion: "1.7.0")
        equal(defaults.string(forKey: WhatsNew.lastSeenKey), "1.8", "running an older build never rolls it back")
    }
}
