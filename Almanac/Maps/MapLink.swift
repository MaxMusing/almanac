import Foundation

/// A link to a place on the map in an answer: `almanac://map?lat=43.65860&lon=-79.38820&name=Toronto%20General%20Hospital`.
/// The `places` tool writes them and clicking one opens the Map page there. It's the only app
/// link answers may carry, so parsing is strict: that scheme and host, nothing but `lat`, `lon`
/// and `name`, each once, plain decimal coordinates in range, and a short name.
struct MapLink: Equatable, Sendable {
    var lat: Double
    var lon: Double
    var name: String

    static let scheme = "almanac"
    static let host = "map"
    static let maxNameLength = 80

    init(lat: Double, lon: Double, name: String) {
        self.lat = lat
        self.lon = lon
        self.name = Self.cleanName(name)
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.host?.lowercased() == Self.host, parts.user == nil, parts.password == nil, parts.port == nil,
            parts.path.isEmpty || parts.path == "/", parts.fragment == nil,
            let items = parts.queryItems, !items.isEmpty, items.count <= 3
        else { return nil }
        var values: [String: String] = [:]
        for item in items {
            guard ["lat", "lon", "name"].contains(item.name), values[item.name] == nil else { return nil }
            values[item.name] = item.value ?? ""
        }
        guard let lat = values["lat"].flatMap(Self.coordinate), (-90...90).contains(lat),
            let lon = values["lon"].flatMap(Self.coordinate), (-180...180).contains(lon)
        else { return nil }
        self.init(lat: lat, lon: lon, name: values["name"] ?? "")
    }

    /// The link, with the name percent-encoded so it can't end a Markdown link early.
    var url: URL {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
        let text = String(format: "%@://%@?lat=%.5f&lon=%.5f&name=%@", Self.scheme, Self.host, lat, lon, encoded)
        return URL(string: text)!
    }

    /// `[Name](almanac://map?…)`, with brackets left out of the name so the link stays whole.
    var markdown: String {
        let text = name.filter { $0 != "[" && $0 != "]" }
        return "[\(text.isEmpty ? "Place" : text)](\(url.absoluteString))"
    }

    /// Plain decimals only: no exponents, hex, `nan` or `inf`, which `Double(_:)` would take.
    private static func coordinate(_ text: String) -> Double? {
        guard text.range(of: #"^-?[0-9]{1,3}(\.[0-9]{1,10})?$"#, options: .regularExpression) != nil else { return nil }
        return Double(text)
    }

    /// One line, no control characters, at most `maxNameLength` characters.
    private static func cleanName(_ name: String) -> String {
        let scalars = name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        let line = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > maxNameLength else { return line }
        return String(line.prefix(maxNameLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
