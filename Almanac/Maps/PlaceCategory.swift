import Foundation

/// A kind of place people look for nearby ("hospitals near here"), matched on the `kind` Protomaps
/// gives points of interest: its builds carry no other category tags. The set is what the data
/// supports (see docs/MAINTAINING.md, Maps): drinking water, toilets and clinics are mapped
/// only in packs with street detail (z15), the rest at z14 too.
struct PlaceCategory: Identifiable, Hashable, Sendable {
    /// Stable, for the UI to pick an icon by and to pass back to `Gazetteer.nearest`.
    let id: String
    let title: String
    let kinds: Set<String>
    /// Folded words and phrases that bring the category up when typed.
    let words: [String]

    static let all: [PlaceCategory] = [
        PlaceCategory(
            id: "hospital", title: "Hospitals", kinds: ["hospital", "emergency_room"],
            words: ["hospital", "hospitals", "emergency", "emergency room", "er"]),
        PlaceCategory(
            id: "clinic", title: "Clinics", kinds: ["clinic", "doctors"],
            words: ["clinic", "clinics", "doctor", "doctors", "medical"]),
        PlaceCategory(
            id: "pharmacy", title: "Pharmacies", kinds: ["pharmacy", "chemist"],
            words: ["pharmacy", "pharmacies", "drugstore", "drug store", "chemist"]),
        PlaceCategory(
            id: "fuel", title: "Fuel", kinds: ["fuel"],
            words: ["fuel", "gas", "gas station", "petrol", "diesel"]),
        PlaceCategory(
            id: "water", title: "Drinking water", kinds: ["drinking_water", "water_point"],
            words: ["drinking water", "water", "water fountain", "tap"]),
        PlaceCategory(
            id: "toilets", title: "Toilets", kinds: ["toilets"],
            words: ["toilet", "toilets", "restroom", "restrooms", "washroom", "washrooms", "bathroom"]),
        PlaceCategory(
            id: "shelter", title: "Shelters",
            kinds: ["shelter", "homeless_shelter", "wilderness_hut", "alpine_hut"],
            words: ["shelter", "shelters", "hut"]),
        PlaceCategory(
            id: "groceries", title: "Groceries",
            kinds: ["supermarket", "grocery", "greengrocer", "convenience", "general", "marketplace"],
            words: ["grocery", "groceries", "supermarket", "food store", "market", "convenience store"]),
        PlaceCategory(
            id: "food", title: "Restaurants", kinds: ["restaurant", "fast_food", "cafe", "food_court"],
            words: ["restaurant", "restaurants", "food", "eat", "cafe", "coffee"]),
        PlaceCategory(
            id: "emergency", title: "Police and fire",
            kinds: ["police", "fire_station", "ems_station", "ambulance_station"],
            words: ["police", "fire station", "fire", "ambulance"]),
        PlaceCategory(
            id: "lodging", title: "Places to stay",
            kinds: ["hotel", "motel", "hostel", "guest_house", "camp_site", "caravan_site", "chalet"],
            words: ["hotel", "hotels", "motel", "hostel", "lodging", "stay", "camping", "campground", "campsite"]),
    ]

    private static let byKind: [String: PlaceCategory] = {
        var out: [String: PlaceCategory] = [:]
        for category in all {
            for kind in category.kinds { out[kind] = category }
        }
        return out
    }()

    static func with(id: String) -> PlaceCategory? { all.first { $0.id == id } }

    /// The category a point of interest's `kind` belongs to.
    static func of(kind: String) -> PlaceCategory? { byKind[kind] }

    /// Categories the typed text asks for: a category word started with at least four letters
    /// ("pharm"), or a category word or phrase among the words typed ("gas near the bridge").
    static func matching(_ query: String) -> [PlaceCategory] {
        let q = PlaceSearch.normalized(query)
        guard !q.isEmpty else { return [] }
        return all.filter { $0.isNamed(by: q) || (q.count >= 4 && $0.words.contains { $0.hasPrefix(q) }) }
    }

    /// Whether one of the category's words or phrases is among the typed words (`normalized`).
    func isNamed(by query: String) -> Bool {
        let padded = " \(query) "
        return words.contains { padded.contains(" \($0) ") }
    }
}

/// How points of interest rank in search, and which ones aren't worth finding by name.
enum PlaceKinds {
    /// Street furniture and the like: named after the street they're on ("College Street" bus
    /// stops), so they'd crowd out the street itself.
    static let ignoredPOIs: Set<String> = [
        "bus_stop", "stop", "tram_stop", "platform", "subway_entrance", "train_station_entrance", "crossing",
        "traffic_signals", "give_way", "street_lamp", "bench", "waste_basket", "post_box", "letter_box", "telephone",
        "vending_machine", "parking_entrance", "parking_exit", "parking_space", "parking_position", "bicycle_parking",
        "motorcycle_parking", "small_electric_vehicle_parking", "stroller_parking", "elevator", "gate", "turning_circle",
        "turning_loop", "level_crossing", "railway_crossing", "tram_crossing", "tram_level_crossing", "milestone", "switch",
        "signal", "buffer_stop", "junction", "mini_roundabout", "motorway_junction", "holding_position", "threshold",
        "speed_camera", "speed_display", "traffic_mirror", "sign", "warning_sign", "electronic_sign", "variable_message_sign",
        "picnic_table", "tree", "tree_stump", "shrub", "dumpster", "grit_bin", "crossover", "spur_junction", "cart_return",
        "trolley_bay", "loading_dock", "receiving_dock", "private_door", "ticket_validator", "relay_box",
        "telephone_control_box", "street_cabinet", "bollard", "entrance", "steps", "footway", "pedestrian", "track",
    ]

    /// Landmarks people look for by name.
    static let landmarks: Set<String> = [
        "aerodrome", "station", "university", "college", "hospital", "stadium", "museum", "national_park", "park", "zoo",
        "theme_park", "attraction", "mall", "library", "townhall", "ferry_terminal", "bus_station", "beach", "golf_course",
        "nature_reserve", "castle", "monument", "cathedral",
    ]

    /// Area labels that repeat what the places layer says better.
    static let minor: Set<String> = [
        "administrative", "political", "place", "neighbourhood", "residential", "industrial", "commercial", "retail",
        "construction", "brownfield", "building", "information", "parking",
    ]

    static func poiRank(kind: String) -> Double {
        if landmarks.contains(kind) { return 90 }
        if PlaceCategory.of(kind: kind) != nil { return 60 }
        if minor.contains(kind) { return 25 }
        return 40
    }
}
