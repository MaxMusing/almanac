# Offline directions: what they would take

Almanac's map has no routing. Search gives straight-line distances, and the `places` tool tells the model not to give directions. This note is what adding them would cost, so the decision can be made with numbers. The sizes are estimates from the projects' own docs and from experience with similar regions, not measured for Almanac; check them before building anything.

## Why the map packs can't route

The PMTiles packs are drawing data. Roads in them are cut at tile edges, simplified per zoom, and carry no turn restrictions, access tags (`motor_vehicle=no`, private roads), speeds or how ways connect at junctions versus bridges. A router needs the OpenStreetMap ways and nodes themselves, so routing means a second download per region, built from OSM extracts (Geofabrik `.osm.pbf`), not from our packs.

## Engines

| Engine | Language | Offline on a Mac | Data per region | Notes |
|---|---|---|---|---|
| **Valhalla** | C++ (MIT) | Yes: it reads tiled graphs from disk (or one tar) with little memory; used embedded on phones | Roughly the size of the region's `.osm.pbf`, about 1 GB for Ontario | Car, bike and foot from one graph, costs chosen per request, turn-by-turn text in many languages. The strongest candidate. |
| **OSRM** | C++ (BSD) | Possible, but its contraction-hierarchy files are several times the `.pbf` and want to be in memory | Several GB for Ontario, per profile (car, bike and foot are separate builds) | Fastest queries; one profile per build is the cost. |
| **GraphHopper** | Java (Apache) | Would need a bundled JVM | Similar to the `.pbf` with its default settings | Good, but a JVM in a Mac app is out of character. |
| **Our own (Swift)** | Swift | Yes | Smallest: only what we keep | Parse the `.pbf`, build a graph with contraction hierarchies, bidirectional search. No turn restrictions, guidance text or profiles without a lot more work. Weeks to get right, months to get good. |

## Shipping it

- **Build:** next to `Scripts/update-maps.sh`, one routing build per region pack: fetch the Geofabrik extract that covers the pack's bbox (their polygons don't match our recipes, so some packs need two extracts merged with osmium), run `valhalla_build_tiles` and `valhalla_build_extract` (Docker on the box), hash the tar, upload it to the same `maps-YYYY-MM` release. All of Protomaps' regions would take a day or two of compute per refresh and roughly double the release's size.
- **Catalog:** a `routing` file on each map entry (url, bytes, sha256, source build), checked by `make catalog-check` like the packs.
- **In the app:** a Library item like the packs: downloaded by `DownloadManager` with the hash required, kept beside the pack in `maps/`, removed with it, offered as "Directions for Ontario (1.1 GB)" in Settings › Maps. Credit Valhalla (MIT) and OSM (ODbL) in `THIRD_PARTY_NOTICES.md`.
- **Code:** Valhalla as an xcframework built like `CoreKiwix` (CMake, plus protobuf, lz4, zlib and Boost headers), a thin Objective-C++ bridge taking a route request and returning the shape and steps, a route line layer in `map.js`/`style.js`, and a Directions panel: from a place the user picks (there is no current location), to the selected place, by car, bike or on foot, with the steps listed and a calm note that roads and closures may have changed since the map was made.

## Effort

For one person who knows the codebase: the xcframework and bridge 1 to 2 weeks (the build is the risk), the build pipeline and catalog about a week, the panel, map layer and tests about a week. **About 3 to 5 weeks**, plus a second download per region the size of its map, and a refresh pipeline to keep alive. A Swift router of our own would take longer and do less.
