import Foundation

/// A web page that opens in the default browser. Only a host and, for the built-in names, a fixed path.
/// Nothing the user says beyond the name or address is sent anywhere.
package struct Site: Sendable, Equatable {
    package let name: String
    package let address: String
    /// From the list below. A spoken address can be misheard, so it is shown on a card first.
    package let isKnown: Bool

    package var url: URL? { URL(string: "https://" + address) }

    /// «YouTube», «nettsiden til NRK», «nrk.no» or «nrk punktum no».
    package init?(_ spoken: String) {
        var key = spoken.lowercased().trimmingCharacters(in: .whitespaces)
        for lead in ["nettsiden til ", "nettsida til ", "nettstedet til ", "nettsiden ", "nettsida ", "nettstedet "]
        where key.hasPrefix(lead) {
            key.removeFirst(lead.count)
            break
        }
        if let (name, address) = Self.byName[key] {
            self.name = name
            self.address = address
            isKnown = true
            return
        }
        let host = key.replacingOccurrences(of: " punktum ", with: ".")
        guard host.utf8.count <= 100,
              let match = host.wholeMatch(of: /(?:[a-z0-9æøå](?:[a-z0-9æøå-]*[a-z0-9æøå])?\.)+([a-z]{2,4})/),
              Self.domains.contains(String(match.1)) else { return nil }
        name = host
        address = host
        isKnown = false
    }

    /// Common endings only, so «åpne rapport.pdf» is never taken for an address.
    private static let domains: Set<String> = ["no", "com", "org", "net", "io", "dev", "eu", "se", "dk", "fi", "is",
                                               "de", "uk", "ai", "tv", "info", "edu", "gov"]

    private static let known: [(name: String, address: String, spoken: [String])] = [
        ("YouTube", "www.youtube.com", ["youtube", "you tube"]),
        ("Google", "www.google.com", ["google"]),
        ("Gmail", "mail.google.com", ["gmail", "g-mail"]),
        ("Google Disk", "drive.google.com", ["google disk", "google drive"]),
        ("Google Kalender", "calendar.google.com", ["google kalender", "google calendar"]),
        ("Google Maps", "www.google.com/maps", ["google maps", "google kart"]),
        ("Netflix", "www.netflix.com", ["netflix"]),
        ("Facebook", "www.facebook.com", ["facebook"]),
        ("Instagram", "www.instagram.com", ["instagram"]),
        ("TikTok", "www.tiktok.com", ["tiktok", "tik tok"]),
        ("LinkedIn", "www.linkedin.com", ["linkedin", "linked in"]),
        ("Reddit", "www.reddit.com", ["reddit"]),
        ("Pinterest", "www.pinterest.com", ["pinterest"]),
        ("Twitch", "www.twitch.tv", ["twitch"]),
        ("Wikipedia", "no.wikipedia.org", ["wikipedia"]),
        ("GitHub", "github.com", ["github", "git hub"]),
        ("NRK", "www.nrk.no", ["nrk"]),
        ("NRK TV", "tv.nrk.no", ["nrk tv"]),
        ("TV 2", "www.tv2.no", ["tv 2", "tv2"]),
        ("VG", "www.vg.no", ["vg"]),
        ("Dagbladet", "www.dagbladet.no", ["dagbladet"]),
        ("Aftenposten", "www.aftenposten.no", ["aftenposten"]),
        ("E24", "e24.no", ["e24"]),
        ("FINN", "www.finn.no", ["finn", "finn.no"]),
        ("Yr", "www.yr.no", ["yr", "yr.no"])
    ]

    private static let byName: [String: (String, String)] = {
        var map: [String: (String, String)] = [:]
        for site in known { for word in site.spoken { map[word] = (site.name, site.address) } }
        return map
    }()
}
