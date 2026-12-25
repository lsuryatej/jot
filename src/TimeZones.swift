import Foundation

/// `3pm IST in New York`, `15:30 London to Tokyo`, `time in Tokyo`.
///
/// Offline: the rules are the system's own zone data, and the names come from
/// its zone list plus the table below.
struct ZoneQuery: Equatable {
    /// What was asked: a time of day, or nil for the time now.
    struct Clock: Equatable {
        let hour: Int
        let minute: Int
        let isTwelveHour: Bool
        let zone: TimeZone
    }
    let clock: Clock?
    let target: TimeZone

    /// The whole line has to be the question. "lunch at 3pm in Tokyo" is a
    /// plan, and "3pm in Tokyo" does not say whose 3pm.
    static func parse(_ tokens: [MathExpression.Token]) -> ZoneQuery? {
        guard tokens.count >= 3 else { return nil }

        if case .identifier(let word) = tokens[0], word.lowercased() == "time", tokens[1] == .word("in"),
           let target = place(tokens[2...]) {
            return ZoneQuery(clock: nil, target: target)
        }

        guard let (hour, minute, isTwelveHour, length) = clockTime(tokens) else { return nil }
        let rest = tokens[length...]
        // Names can hold a small word themselves ("Port of Spain"), so every
        // "in" and "to" is tried as the one in the middle.
        for middle in rest.indices where rest[middle] == .word("in") || rest[middle] == .word("to") {
            if let zone = place(rest[..<middle]), let target = place(rest[(middle + 1)...]) {
                return ZoneQuery(clock: Clock(hour: hour, minute: minute, isTwelveHour: isTwelveHour, zone: zone), target: target)
            }
        }
        return nil
    }

    private static func clockTime(_ tokens: [MathExpression.Token]) -> (hour: Int, minute: Int, isTwelveHour: Bool, length: Int)? {
        var hour: Int, minute = 0
        switch tokens[0] {
        case .identifier(let word) where word.lowercased() == "noon": return (12, 0, true, 1)
        case .identifier(let word) where word.lowercased() == "midnight": return (0, 0, true, 1)
        case .duration(let seconds, showsSeconds: false):
            hour = Int(seconds) / 3600
            minute = Int(seconds) / 60 % 60
        case .number(let value) where value >= 1 && value <= 12 && value == value.rounded():
            hour = Int(value)
        default: return nil
        }
        if case .identifier(let word) = tokens[1], ["am", "pm"].contains(word.lowercased()) {
            guard 1...12 ~= hour else { return nil }
            hour = hour % 12 + (word.lowercased() == "pm" ? 12 : 0)
            return (hour, minute, true, 2)
        }
        // A bare "3" is not a time, the same as in reminders.
        guard case .duration = tokens[0], hour < 24 else { return nil }
        return (hour, minute, false, 1)
    }

    func evaluate(context: MathContext) -> MathExpression.Value {
        let here = clock?.zone ?? context.calendar.timeZone
        let day = DateMath.dayNumber(of: context.now, in: here)
        var moment = context.now
        if let clock {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = here
            var parts = calendar.dateComponents([.year, .month, .day], from: context.now)
            parts.hour = clock.hour
            parts.minute = clock.minute
            moment = calendar.date(from: parts) ?? context.now
        }
        let there = moment.timeIntervalSince1970 + Double(target.secondsFromGMT(for: moment)) - Double(day) * 86400
        return MathExpression.Value(
            amount: (there / 60).rounded(.down),
            unit: clock?.isTwelveHour ?? context.usesTwelveHourClock ? MathMarker.twelveHourTime : MathMarker.twentyFourHourTime
        )
    }

    /// "4:30 AM", "00:30 +1 day".
    static func format(_ value: MathExpression.Value) -> String {
        let minutes = Int(value.amount)
        let day = Int((value.amount / 1440).rounded(.down))
        let hour = (minutes - day * 1440) / 60, minute = (minutes - day * 1440) % 60
        let text = value.unit == MathMarker.twelveHourTime
            ? String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour < 12 ? "AM" : "PM")
            : String(format: "%02d:%02d", hour, minute)
        return day == 0 ? text : text + String(format: " %+d day%@", day, abs(day) == 1 ? "" : "s")
    }

    // MARK: - Places

    private static func place(_ tokens: ArraySlice<MathExpression.Token>) -> TimeZone? {
        guard !tokens.isEmpty, tokens.count <= 4 else { return nil }
        var words: [String] = []
        for token in tokens {
            switch token {
            case .identifier(let word), .word(let word): words.append(word)
            default: return nil
            }
        }
        let name = words.joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        if let minutes = offsets[name] { return TimeZone(secondsFromGMT: minutes * 60) }
        return zones[name].flatMap(TimeZone.init(identifier:))
    }

    /// Abbreviations that name one fixed offset. EST is standard time even in
    /// July, because that is what it says; ET is whatever New York is doing.
    /// Where several places share one, the choice is: IST India, CST the US,
    /// BST Britain, GST the Gulf.
    private static let offsets: [String: Int] = [
        "utc": 0, "gmt": 0, "z": 0, "wet": 0, "west": 60, "bst": 60, "cet": 60, "cest": 120, "eet": 120, "eest": 180,
        "msk": 180, "sast": 120, "gst": 240, "pkt": 300, "ist": 330, "npt": 345, "ict": 420, "wib": 420,
        "sgt": 480, "hkt": 480, "pht": 480, "awst": 480, "jst": 540, "kst": 540, "acst": 570, "aest": 600, "acdt": 630,
        "aedt": 660, "nzst": 720, "nzdt": 780,
        "est": -300, "edt": -240, "cst": -360, "cdt": -300, "mst": -420, "mdt": -360, "pst": -480, "pdt": -420,
        "akst": -540, "akdt": -480, "hst": -600, "brt": -180, "art": -180,
    ]

    /// The system's list names one city per zone ("Asia/Kolkata"), which
    /// misses most of the places people actually type.
    private static let zones: [String: String] = {
        var zones: [String: String] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            let parts = identifier.split(separator: "/")
            guard parts.count == 2 else { continue }
            zones[parts[1].replacingOccurrences(of: "_", with: " ").lowercased()] = identifier
        }
        // Islands to the system, holidays to everyone else.
        zones["christmas"] = nil
        zones["easter"] = nil
        let more: [String: String] = [
            "Asia/Kolkata": "india,mumbai,bombay,delhi,new delhi,bangalore,bengaluru,hyderabad,chennai,madras,pune,kolkata,calcutta,ahmedabad,jaipur,goa,kochi",
            "America/New_York": "et,nyc,new york city,boston,washington,washington dc,dc,miami,atlanta,philadelphia,orlando,charlotte,pittsburgh",
            "America/Chicago": "ct,austin,dallas,houston,san antonio,minneapolis,nashville,new orleans,st louis,kansas city,milwaukee",
            "America/Denver": "mt,salt lake city,boulder,albuquerque",
            "America/Los_Angeles": "pt,la,sf,san francisco,seattle,san diego,san jose,portland,las vegas,sacramento,california,cupertino",
            "Pacific/Honolulu": "hawaii",
            "America/Toronto": "ottawa,montreal,quebec",
            "America/Edmonton": "calgary",
            "America/Sao_Paulo": "rio,rio de janeiro,brasilia",
            "America/Argentina/Buenos_Aires": "buenos aires,argentina",
            "Europe/London": "uk,england,scotland,wales,manchester,edinburgh,glasgow,birmingham,liverpool,oxford,cambridge",
            "Europe/Dublin": "ireland",
            "Europe/Paris": "france,lyon,marseille",
            "Europe/Berlin": "germany,munich,frankfurt,hamburg,cologne,stuttgart,dusseldorf",
            "Europe/Zurich": "switzerland,geneva,basel",
            "Europe/Madrid": "spain,barcelona,valencia,seville",
            "Europe/Rome": "italy,milan,naples,florence,venice,turin",
            "Europe/Amsterdam": "netherlands,rotterdam,the hague",
            "Europe/Brussels": "belgium",
            "Europe/Vienna": "austria",
            "Europe/Stockholm": "sweden",
            "Europe/Oslo": "norway",
            "Europe/Copenhagen": "denmark",
            "Europe/Helsinki": "finland",
            "Europe/Warsaw": "poland,krakow",
            "Europe/Athens": "greece",
            "Europe/Lisbon": "porto",
            "Europe/Kiev": "kyiv,ukraine",
            "Europe/Istanbul": "turkey,ankara",
            "Asia/Dubai": "uae,abu dhabi",
            "Asia/Riyadh": "saudi arabia,jeddah",
            "Asia/Qatar": "doha",
            "Asia/Jerusalem": "israel,tel aviv",
            "Asia/Karachi": "pakistan,lahore,islamabad",
            "Asia/Katmandu": "kathmandu,nepal",
            "Asia/Dhaka": "bangladesh",
            "Asia/Colombo": "sri lanka",
            "Asia/Shanghai": "china,beijing,shenzhen,guangzhou,hangzhou",
            "Asia/Hong_Kong": "hk",
            "Asia/Taipei": "taiwan",
            "Asia/Tokyo": "japan,osaka,kyoto",
            "Asia/Seoul": "korea,south korea,busan",
            "Asia/Bangkok": "thailand,phuket",
            "Asia/Ho_Chi_Minh": "ho chi minh city,hanoi,vietnam,saigon",
            "Asia/Kuala_Lumpur": "malaysia,kl",
            "Asia/Manila": "philippines",
            "Asia/Makassar": "bali,denpasar",
            "Australia/Sydney": "aet,canberra",
            "Australia/Perth": "perth",
            "Pacific/Auckland": "new zealand,wellington,christchurch",
            "Africa/Johannesburg": "south africa,cape town,durban",
            "Africa/Cairo": "egypt",
            "Africa/Nairobi": "kenya",
            "Africa/Lagos": "nigeria,abuja",
        ]
        for (identifier, names) in more {
            for name in names.split(separator: ",") { zones[String(name)] = identifier }
        }
        return zones
    }()
}
