import Foundation

/// Distances between places, along the Earth's surface.
enum PlaceDistance {
    /// Mean Earth radius (IUGG), in metres.
    static let earthRadius = 6_371_008.8

    /// Great-circle distance in metres (haversine).
    static func meters(from a: (lon: Double, lat: Double), to b: (lon: Double, lat: Double)) -> Double {
        let lat1 = a.lat * .pi / 180
        let lat2 = b.lat * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.lon - a.lon) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    static func meters(from a: (lon: Double, lat: Double), to place: MapPlace) -> Double {
        meters(from: a, to: (place.lon, place.lat))
    }

    /// To the nearest corner or edge of a street's or river's box (zero inside it); to the
    /// point for anything else. A long street is near wherever any of it is.
    static func meters(from a: (lon: Double, lat: Double), toNearestPartOf place: MapPlace) -> Double {
        guard let b = place.bounds, b.count == 4 else { return meters(from: a, to: place) }
        return meters(from: a, to: (min(max(a.lon, b[0]), b[2]), min(max(a.lat, b[1]), b[3])))
    }

    /// Roughly how far apart two places are: between their boxes when they have them (zero
    /// when they overlap), else between their points.
    static func gap(between a: MapPlace, and b: MapPlace) -> Double {
        let boxA = a.bounds?.count == 4 ? a.bounds! : [a.lon, a.lat, a.lon, a.lat]
        let boxB = b.bounds?.count == 4 ? b.bounds! : [b.lon, b.lat, b.lon, b.lat]
        let dLon = max(0, max(boxA[0], boxB[0]) - min(boxA[2], boxB[2]))
        let dLat = max(0, max(boxA[1], boxB[1]) - min(boxA[3], boxB[3]))
        let lat = (a.lat + b.lat) / 2 * .pi / 180
        return hypot(dLon * 111_320 * cos(lat), dLat * 110_574)
    }
}

extension Format {
    /// "800 m", "1.2 km", "12 km"; miles and feet where the locale measures roads in them
    /// ("0.5 mi", "300 ft"). Numbers follow the locale ("1,2 km").
    static func distance(_ meters: Double, locale: Locale = .current) -> String {
        let meters = max(0, meters)
        func number(_ value: Double, decimals: Int) -> String {
            value.formatted(.number.precision(.fractionLength(decimals)).locale(locale))
        }
        if usesMiles(locale) {
            let feet = meters / 0.3048
            let miles = meters / 1609.344
            if miles < 0.1 { return "\(number(max(50, (feet / 50).rounded() * 50), decimals: 0)) ft" }
            return miles < 10 ? "\(number(miles, decimals: 1)) mi" : "\(number(miles.rounded(), decimals: 0)) mi"
        }
        let rounded = meters < 100 ? max(10, (meters / 10).rounded() * 10) : (meters / 50).rounded() * 50
        if rounded < 1000 { return "\(number(rounded, decimals: 0)) m" }
        let km = meters / 1000
        return km < 9.95 ? "\(number(km, decimals: 1)) km" : "\(number(km.rounded(), decimals: 0)) km"
    }

    /// The US, the UK and a few others sign roads in miles.
    private static func usesMiles(_ locale: Locale) -> Bool {
        switch locale.measurementSystem {
        case .us, .uk: true
        default: false
        }
    }
}
