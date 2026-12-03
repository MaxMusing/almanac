# Map fixtures

Small real extracts of Protomaps build 20261130 for the place index tests (`AlmanacTests/PlaceIndexTests.swift`).
Map data © OpenStreetMap contributors, under the Open Database License (see `THIRD_PARTY_NOTICES.md`).

| File | Cut with go-pmtiles 1.31.2 | Size |
|---|---|---|
| `toronto-downtown.pmtiles` | `pmtiles extract https://build.protomaps.com/20261130.pmtiles toronto-downtown.pmtiles --bbox=-79.400,43.652,-79.378,43.665 --minzoom=12 --maxzoom=15` | 1.1 MB |
| `montreal-overview.pmtiles` | `pmtiles extract https://build.protomaps.com/20261130.pmtiles montreal-overview.pmtiles --bbox=-73.62,45.49,-73.54,45.53 --minzoom=6 --maxzoom=8` | 0.4 MB |

The tests expect what these hold (Toronto General Hospital, College Street across z14 tiles, "Montréal" with `name:en` "Montreal"),
so re-cutting them from a newer build may need the assertions checked.
