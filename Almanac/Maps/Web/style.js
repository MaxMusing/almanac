// Almanac's map style: warm light and dark palettes over Protomaps' basemap layers, a curated
// set of useful places with badge icons drawn here (no network, no extra files), and the
// article pin and selection overlays. Everything is built into one style object so a theme
// change is a cheap `setStyle(…, {diff: true})` that keeps pins, selection and camera.
(function () {
  'use strict';

  // MARK: Palettes

  var palettes = {
    light: {
      land: '#f5f3ef', water: '#c9d8e2', waterLabel: '#5f7e93', waterHalo: 'rgba(201,216,226,0.7)',
      park: '#dde7d3', parkDeep: '#d3e0c8', wood: '#d8e3cd', scrub: '#e1e7d8', glacier: '#fbfbfa',
      sand: '#eee8db', beach: '#f1e9d6', hospital: '#f4e6e1', school: '#f1ede7', industrial: '#eeebe6',
      aerodrome: '#e9e8eb', runway: '#dedde2', pedestrian: '#efebe5', zoo: '#e1e8d8', military: '#ebe8e3',
      urban: '#efece6', farmland: '#eff0e6', grassland: '#e9eee0', barren: '#f2eee4', forest: '#e1e9d8',
      buildings: '#ebe7e1', buildingsLine: '#e1dcd4',
      minor: '#ffffff', minorCasing: '#e4ded5', service: '#fbfaf8', other: '#e9e4dc',
      major: '#ffffff', majorCasing: '#dcd3c7', highway: '#f8dcc6', highwayCasing: '#e4bfa3',
      highwayLow: '#efd3bf', link: '#fbe6d6', tunnel: '#ece7e0', tunnelCasing: '#ddd6cc',
      rail: '#c9c1b6', boundary: '#c3b9ae', country: '#ad9f90',
      text: '#2f2b27', textSecondary: '#6f6860', textTertiary: '#958c83', halo: '#f5f3ef',
      roadText: '#7a736b', roadHalo: '#ffffff', country_text: '#6b6259', state: '#a0968b'
    },
    dark: {
      land: '#22211f', water: '#18222a', waterLabel: '#6d8698', waterHalo: 'rgba(24,34,42,0.7)',
      park: '#232a23', parkDeep: '#252d25', wood: '#242b24', scrub: '#252a23', glacier: '#2b2b2b',
      sand: '#2a2824', beach: '#2c2924', hospital: '#2e2523', school: '#292724', industrial: '#272624',
      aerodrome: '#282729', runway: '#323134', pedestrian: '#282725', zoo: '#252a23', military: '#272624',
      urban: '#252422', farmland: '#232420', grassland: '#232621', barren: '#262521', forest: '#222822',
      buildings: '#2b2a27', buildingsLine: '#33312e',
      minor: '#302e2b', minorCasing: '#272624', service: '#2b2a27', other: '#2d2b28',
      major: '#46433e', majorCasing: '#2b2927', highway: '#5c4436', highwayCasing: '#3a2d25',
      highwayLow: '#4e3a2f', link: '#4a3a30', tunnel: '#2c2b28', tunnelCasing: '#252422',
      rail: '#45423e', boundary: '#45413c', country: '#57504a',
      text: '#ece8e2', textSecondary: '#a8a199', textTertiary: '#857e77', halo: '#1f1e1c',
      roadText: '#968f87', roadHalo: '#22211f', country_text: '#b5ada4', state: '#7c756d'
    }
  };

  var accent = { light: '#c75238', dark: '#eb7a59' };

  function flavor(theme) {
    var p = palettes[theme], f = basemaps.namedFlavor(theme);
    var set = {
      background: p.land, earth: p.land, water: p.water, ocean_label: p.waterLabel,
      park_a: p.park, park_b: p.parkDeep, wood_a: p.wood, wood_b: p.wood, scrub_a: p.scrub, scrub_b: p.scrub,
      glacier: p.glacier, sand: p.sand, beach: p.beach, hospital: p.hospital, school: p.school,
      industrial: p.industrial, aerodrome: p.aerodrome, runway: p.runway, pedestrian: p.pedestrian, zoo: p.zoo,
      military: p.military, pier: p.pedestrian, buildings: p.buildings,
      other: p.other, minor_service: p.service, minor_a: p.minor, minor_b: p.minor, link: p.link,
      major: p.major, highway: p.highway, railway: p.rail, boundaries: p.boundary,
      minor_service_casing: p.minorCasing, minor_casing: p.minorCasing, link_casing: p.highwayCasing,
      major_casing_late: p.majorCasing, major_casing_early: p.majorCasing,
      highway_casing_late: p.highwayCasing, highway_casing_early: p.highwayCasing,
      bridges_other_casing: p.minorCasing, bridges_minor_casing: p.minorCasing, bridges_link_casing: p.highwayCasing,
      bridges_major_casing: p.majorCasing, bridges_highway_casing: p.highwayCasing,
      bridges_other: p.other, bridges_minor: p.minor, bridges_link: p.link, bridges_major: p.major, bridges_highway: p.highway,
      tunnel_other_casing: p.tunnelCasing, tunnel_minor_casing: p.tunnelCasing, tunnel_link_casing: p.tunnelCasing,
      tunnel_major_casing: p.tunnelCasing, tunnel_highway_casing: p.tunnelCasing,
      tunnel_other: p.tunnel, tunnel_minor: p.tunnel, tunnel_link: p.tunnel, tunnel_major: p.tunnel, tunnel_highway: p.tunnel,
      roads_label_minor: p.roadText, roads_label_minor_halo: p.roadHalo, roads_label_major: p.roadText, roads_label_major_halo: p.roadHalo,
      subplace_label: p.textTertiary, subplace_label_halo: p.halo, city_label: p.text, city_label_halo: p.halo,
      state_label: p.state, state_label_halo: p.halo, country_label: p.country_text,
      address_label: p.textTertiary, address_label_halo: p.halo,
      landcover: {
        grassland: p.grassland, barren: p.barren, urban_area: p.urban, farmland: p.farmland,
        glacier: p.glacier, scrub: p.scrub, forest: p.forest
      }
    };
    return Object.assign({}, f, set);
  }

  // MARK: Places worth showing

  // Badge colors per category: [light, dark]. Glyphs are drawn white on the badge.
  var categories = {
    medical: ['#d2483f', '#e0605a'],
    safety: ['#3b6cb4', '#5585cc'],
    water: ['#2f8cc0', '#3f9bd0'],
    food: ['#3d8a58', '#4c9a67'],
    transit: ['#5d6b7b', '#76869a'],
    park: ['#5f8f5c', '#6c9b68'],
    landmark: ['#8a6a9c', '#9b7cae']
  };

  // kind → [category, glyph, earliest zoom, priority (lower wins collisions)]
  var poiKinds = {
    hospital: ['medical', 'cross', 12, 0],
    clinic: ['medical', 'cross', 16, 1],
    doctors: ['medical', 'cross', 17, 3],
    pharmacy: ['medical', 'pill', 16, 2],
    police: ['safety', 'shield', 14, 1],
    fire_station: ['safety', 'flame', 14, 1],
    shelter: ['safety', 'house', 16, 4],
    drinking_water: ['water', 'drop', 16, 3],
    supermarket: ['food', 'basket', 15, 5],
    station: ['transit', 'train', 12, 4],
    bus_station: ['transit', 'bus', 14, 5],
    ferry_terminal: ['transit', 'ferry', 13, 5],
    aerodrome: ['transit', 'plane', 11, 4],
    park: ['park', 'tree', 12, 8],
    nature_reserve: ['park', 'tree', 12, 8],
    national_park: ['park', 'tree', 9, 7],
    museum: ['landmark', 'columns', 14, 6],
    library: ['landmark', 'book', 16, 6],
    university: ['landmark', 'cap', 14, 6],
    college: ['landmark', 'cap', 16, 7]
  };
  // These show as soon as the tile has them; the rest also wait for Protomaps' own min_zoom.
  var eager = { hospital: 1, police: 1, fire_station: 1, station: 1 };

  function poiMatch(fn, fallback) {
    var m = ['match', ['get', 'kind']];
    Object.keys(poiKinds).forEach(function (k) { m.push(k, fn(k, poiKinds[k])); });
    m.push(fallback);
    return m;
  }

  var nameExpr = ['coalesce', ['get', 'name:en'], ['get', 'name']];

  function poiLayer(id, source, theme) {
    var p = palettes[theme];
    var shown = poiMatch(function (k, d) {
      return eager[k] ? d[2] : ['max', d[2], ['+', ['get', 'min_zoom'], k === 'park' ? 1 : 0]];
    }, 99);
    var filter = ['all', ['in', ['get', 'kind'], ['literal', Object.keys(poiKinds)]], ['>=', ['zoom'], shown]];
    // Shelters and parks without a name are bus shelters and verges; skip them.
    filter.push(['any', ['has', 'name'], ['!', ['in', ['get', 'kind'], ['literal', ['shelter', 'park']]]]]);
    var textColor = poiMatch(function (k, d) { return mix(categories[d[0]][theme === 'dark' ? 1 : 0], p.text, theme === 'dark' ? 0.45 : 0.35); }, p.textSecondary);
    return {
      id: id, type: 'symbol', source: source, 'source-layer': 'pois', filter: filter,
      layout: {
        'icon-image': ['concat', 'alm-poi-', poiMatch(function (k, d) { return d[0] + '-' + d[1]; }, '')],
        'icon-size': ['interpolate', ['linear'], ['zoom'], 12, 0.85, 16, 1],
        'icon-padding': 3,
        'symbol-sort-key': ['+', ['*', poiMatch(function (k, d) { return d[3]; }, 9), 100], ['get', 'min_zoom']],
        'text-field': ['step', ['zoom'], '', 14, nameExpr],
        'text-font': ['match', ['get', 'kind'], ['hospital', 'station'], ['literal', ['Noto Sans Medium']], ['literal', ['Noto Sans Regular']]],
        'text-size': ['interpolate', ['linear'], ['zoom'], 14, 10.5, 18, 12.5],
        'text-max-width': 8, 'text-line-height': 1.15,
        'text-variable-anchor': ['left', 'right', 'top', 'bottom'],
        'text-radial-offset': 0.95, 'text-justify': 'auto', 'text-optional': true, 'text-padding': 2
      },
      paint: { 'text-color': textColor, 'text-halo-color': p.halo, 'text-halo-width': 1.4, 'text-halo-blur': 0.3 }
    };
  }

  // MARK: Tuning Protomaps' layers

  var dropped = { pois: 1, roads_oneway: 1 };

  function tune(layer, theme) {
    var p = palettes[theme], id = layer.id, L = layer.layout = layer.layout || {}, P = layer.paint = layer.paint || {};
    // Plain names only: no other scripts' fontstacks, which aren't on disk.
    if (layer.type === 'symbol' && L['text-field'] && JSON.stringify(L['text-field']).indexOf('"name') >= 0) {
      L['text-field'] = nameExpr;
    }
    switch (id) {
      case 'landcover':
        P['fill-opacity'] = ['interpolate', ['linear'], ['zoom'], 5, 1, 8, 0];
        break;
      case 'landuse_park':
        P['fill-opacity'] = ['interpolate', ['linear'], ['zoom'], 6, 0, 10, 1];
        break;
      case 'landuse_urban_green':
        P['fill-color'] = p.park; P['fill-opacity'] = 0.8;
        break;
      case 'water_river': case 'water_stream':
        P['line-color'] = p.water;
        break;
      case 'buildings':
        layer.minzoom = 13;
        P['fill-color'] = p.buildings;
        P['fill-outline-color'] = p.buildingsLine;
        P['fill-opacity'] = ['interpolate', ['linear'], ['zoom'], 13, 0, 14.5, 1];
        break;
      case 'roads_highway':
        P['line-color'] = ['interpolate', ['linear'], ['zoom'], 6, p.highwayLow, 10, p.highway];
        P['line-width'] = ['interpolate', ['exponential', 1.6], ['zoom'], 3, 0, 6, 0.9, 10, 1.4, 12, 2, 15, 5.5, 18, 16];
        break;
      case 'roads_major':
        P['line-width'] = ['interpolate', ['exponential', 1.6], ['zoom'], 7, 0, 12, 1.4, 15, 3.2, 18, 13];
        if (theme === 'light') P['line-color'] = ['interpolate', ['linear'], ['zoom'], 11, '#e4dbcf', 12.5, p.major];
        break;
      case 'roads_minor':
        P['line-color'] = ['interpolate', ['linear'], ['zoom'], 12, p.other, 15, p.minor];
        P['line-opacity'] = ['interpolate', ['linear'], ['zoom'], 11.5, 0, 13, 1];
        break;
      case 'roads_major_casing_early':
        // At regional scale arterials are single quiet lines; casings come in with the city.
        P['line-opacity'] = ['interpolate', ['linear'], ['zoom'], 10.5, 0, 12, 1];
        break;
      case 'roads_minor_casing': case 'roads_minor_service_casing':
        P['line-opacity'] = ['interpolate', ['linear'], ['zoom'], 13, 0, 14.5, 1];
        break;
      case 'roads_other':
        layer.minzoom = 14;
        P['line-dasharray'] = [3, 1.5];
        P['line-width'] = ['interpolate', ['exponential', 1.6], ['zoom'], 14, 0.6, 20, 6];
        break;
      case 'roads_rail':
        // Mainline and light rail above ground; streetcar tracks and subways would draw over streets.
        layer.filter = ['all', ['==', ['get', 'kind'], 'rail'], ['in', ['get', 'kind_detail'], ['literal', ['rail', 'light_rail']]],
          ['!', ['has', 'is_tunnel']]];
        P['line-opacity'] = ['interpolate', ['linear'], ['zoom'], 8, 0, 11, 1];
        P['line-width'] = ['interpolate', ['exponential', 1.4], ['zoom'], 8, 0.4, 14, 1, 18, 2.5];
        delete P['line-dasharray'];
        break;
      case 'boundaries_country':
        P['line-color'] = p.country;
        P['line-width'] = ['interpolate', ['linear'], ['zoom'], 2, 0.6, 8, 1.2];
        P['line-dasharray'] = ['literal', [1, 0]];
        break;
      case 'boundaries':
        P['line-color'] = p.boundary;
        P['line-width'] = ['interpolate', ['linear'], ['zoom'], 3, 0.4, 8, 0.8];
        P['line-dasharray'] = ['literal', [3, 2]];
        break;
      case 'roads_shields':
        // Shields only for highways, sparsely, once the map is regional.
        layer.minzoom = 10;
        layer.filter = ['all', ['==', ['get', 'kind'], 'highway'], ['has', 'shield_text'], ['<=', ['length', ['get', 'shield_text']], 4]];
        L['icon-size'] = 0.7; L['text-size'] = 7.5; L['symbol-spacing'] = 600; L['icon-padding'] = 12;
        P['text-color'] = theme === 'dark' ? '#cfc8bf' : '#6a6159';
        if (theme === 'dark') P['icon-opacity'] = 0.75;
        break;
      case 'roads_labels_major':
        layer.minzoom = 12;
        L['text-font'] = ['Noto Sans Regular'];
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 12, 10.5, 16, 12.5];
        L['symbol-spacing'] = 350;
        P['text-halo-width'] = 1.4;
        break;
      case 'roads_labels_minor':
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 15, 10.5, 18, 12];
        P['text-halo-width'] = 1.4;
        break;
      case 'water_waterway_label':
        L['text-font'] = ['Noto Sans Italic']; L['text-size'] = 11; L['text-letter-spacing'] = 0.05;
        P['text-color'] = p.waterLabel; P['text-halo-color'] = p.waterHalo; P['text-halo-width'] = 1;
        break;
      case 'water_label_ocean':
        L['text-font'] = ['Noto Sans Italic'];
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 2, 10, 6, 13, 10, 14];
        L['text-letter-spacing'] = 0.18;
        P['text-color'] = p.waterLabel; P['text-halo-color'] = p.waterHalo; P['text-halo-width'] = 0.8;
        break;
      case 'water_label_lakes':
        L['text-font'] = ['Noto Sans Italic'];
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 4, 10, 8, 12, 14, 13];
        L['text-letter-spacing'] = 0.04;
        P['text-color'] = p.waterLabel; P['text-halo-color'] = p.waterHalo; P['text-halo-width'] = 0.8;
        break;
      case 'earth_label_islands':
        L['text-font'] = ['Noto Sans Italic']; L['text-size'] = 10.5; L['text-letter-spacing'] = 0.02;
        P['text-color'] = p.textTertiary; P['text-halo-color'] = p.halo; P['text-halo-width'] = 1.2;
        break;
      case 'places_country':
        L['text-font'] = ['Noto Sans Medium'];
        L['text-transform'] = 'uppercase';
        L['text-letter-spacing'] = 0.14;
        L['text-max-width'] = 7;
        L['text-size'] = ['interpolate', ['linear'], ['zoom'],
          2, ['case', ['<', ['get', 'population_rank'], 10], 8.5, 10.5], 6, ['case', ['<', ['get', 'population_rank'], 8], 10, 14]];
        P['text-color'] = p.country_text; P['text-halo-color'] = p.halo; P['text-halo-width'] = 1.2;
        break;
      case 'places_region':
        L['text-font'] = ['Noto Sans Medium'];
        L['text-transform'] = 'uppercase';
        L['text-letter-spacing'] = 0.16;
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 3, 9, 7, 12];
        L['text-max-width'] = 8;
        L['text-padding'] = 6;
        P['text-color'] = p.state; P['text-halo-color'] = p.halo; P['text-halo-width'] = 1.2;
        // Abbreviations at continent scale, full names once a state fills the view.
        L['text-field'] = ['step', ['zoom'], ['coalesce', ['get', 'ref'], nameExpr], 5, nameExpr];
        break;
      case 'places_subplace':
        L['text-font'] = ['Noto Sans Medium'];
        L['text-size'] = ['interpolate', ['linear'], ['zoom'], 11, 9, 14, 10.5, 17, 12];
        L['text-letter-spacing'] = 0.12;
        L['text-padding'] = ['interpolate', ['linear'], ['zoom'], 11, 14, 15, 24];
        P['text-color'] = p.textTertiary; P['text-halo-color'] = p.halo; P['text-halo-width'] = 1.4;
        // Neighbourhoods wait a zoom longer than Protomaps shows them.
        layer.filter = ['all', ['in', ['get', 'kind'], ['literal', ['neighbourhood', 'macrohood']]],
          ['>=', ['zoom'], ['+', ['get', 'min_zoom'], 1]]];
        break;
      case 'places_locality':
        // Fewer, calmer towns: a zoom later than Protomaps, with more room around each label.
        layer.filter = ['all', ['==', ['get', 'kind'], 'locality'],
          ['>=', ['zoom'], ['+', ['get', 'min_zoom'], ['case', ['<=', ['get', 'min_zoom'], 4], 0, 1]]]];
        L['icon-image'] = ['step', ['zoom'], ['case', ['==', ['get', 'capital'], 'yes'], 'alm-capital', 'alm-town'], 8, ''];
        L['icon-size'] = 1;
        L['text-font'] = ['case', ['<=', ['get', 'min_zoom'], 6], ['literal', ['Noto Sans Medium']], ['literal', ['Noto Sans Regular']]];
        L['text-size'] = ['interpolate', ['linear'], ['zoom'],
          3, ['case', ['<=', ['get', 'min_zoom'], 3], 12, 10.5],
          6, ['case', ['<=', ['get', 'min_zoom'], 5], 13.5, 11.5],
          9, ['case', ['<=', ['get', 'min_zoom'], 6], 16, ['<=', ['get', 'min_zoom'], 8], 13.5, 12],
          13, ['case', ['<=', ['get', 'min_zoom'], 6], 20, ['<=', ['get', 'min_zoom'], 9], 15, 13]];
        L['text-padding'] = ['interpolate', ['linear'], ['zoom'], 3, 8, 8, 10, 12, 14];
        L['text-radial-offset'] = 0.45;
        P['text-color'] = ['case', ['<=', ['get', 'min_zoom'], 8], p.text, p.textSecondary];
        P['text-halo-color'] = p.halo; P['text-halo-width'] = 1.5; P['text-halo-blur'] = 0.4;
        break;
      case 'address_label':
        P['text-color'] = p.textTertiary;
        break;
    }
    return layer;
  }

  function baseLayers(source, theme, overview) {
    var out = [];
    basemaps.layers(source, flavor(theme), { lang: 'en' }).forEach(function (layer) {
      if (dropped[layer.id] || (!overview && layer.type === 'background')) return;
      out.push(tune(layer, theme));
    });
    // Curated places sit just under the place labels.
    var at = out.findIndex(function (l) { return l.id === 'places_subplace'; });
    out.splice(at < 0 ? out.length : at, 0, poiLayer('pois', source, theme));
    out.forEach(function (l) { l.id = source + ':' + l.id; });
    return out;
  }

  // MARK: Overlays: article pins, search results and the selection

  // A result pin's colour: its category's badge colour, else the accent.
  function tintColor(theme) {
    var m = ['match', ['get', 'tint']], i = theme === 'dark' ? 1 : 0;
    Object.keys(categories).forEach(function (k) { m.push(k, categories[k][i]); });
    m.push(accent[theme]);
    return m;
  }

  function hoverFilter(id) {
    return ['==', ['get', 'id'], id || ''];
  }

  function overlays(theme, pins, selected, results, hovered) {
    var p = palettes[theme], a = accent[theme], dark = theme === 'dark';
    var chip = dark ? '#2c2a27' : '#ffffff';
    var clusterRadius = ['interpolate', ['linear'], ['get', 'point_count'], 3, 9, 20, 11, 100, 13, 500, 15.5];
    var sources = {
      pins: {
        type: 'geojson', data: pins || { type: 'FeatureCollection', features: [] },
        cluster: true, clusterRadius: 52, clusterMaxZoom: 12, clusterMinPoints: 3
      },
      results: { type: 'geojson', data: resultsData(results) },
      selection: { type: 'geojson', data: selectionData(selected) }
    };
    var layers = [
      {
        id: 'pin-cluster-shadow', type: 'circle', source: 'pins', filter: ['has', 'point_count'],
        paint: {
          'circle-color': '#000000', 'circle-opacity': dark ? 0.35 : 0.1, 'circle-blur': 0.5,
          'circle-radius': ['+', clusterRadius, 2.5], 'circle-translate': [0, 1]
        }
      },
      {
        id: 'pin-clusters', type: 'circle', source: 'pins', filter: ['has', 'point_count'],
        paint: {
          'circle-color': chip, 'circle-radius': clusterRadius,
          'circle-stroke-color': a, 'circle-stroke-opacity': dark ? 0.7 : 0.55, 'circle-stroke-width': 1.25
        }
      },
      {
        id: 'pin-count', type: 'symbol', source: 'pins', filter: ['has', 'point_count'],
        layout: {
          'text-field': ['get', 'point_count_abbreviated'], 'text-font': ['Noto Sans Medium'],
          'text-size': ['interpolate', ['linear'], ['get', 'point_count'], 3, 9.5, 100, 10.5],
          'text-allow-overlap': true, 'text-ignore-placement': true
        },
        paint: { 'text-color': dark ? mix(a, '#ffffff', 0.25) : mix(a, '#000000', 0.25) }
      },
      {
        id: 'pins', type: 'circle', source: 'pins', filter: ['!', ['has', 'point_count']],
        paint: {
          'circle-color': a, 'circle-radius': ['interpolate', ['linear'], ['zoom'], 6, 3.2, 14, 4.5],
          'circle-stroke-color': chip, 'circle-stroke-width': 1.5, 'circle-opacity': 0.92
        }
      },
      {
        id: 'pin-labels', type: 'symbol', source: 'pins', filter: ['!', ['has', 'point_count']], minzoom: 13,
        layout: {
          'text-field': ['get', 'title'], 'text-font': ['Noto Sans Medium'], 'text-size': 11,
          'text-variable-anchor': ['top', 'bottom', 'left', 'right'], 'text-radial-offset': 0.7,
          'text-justify': 'auto', 'text-max-width': 9, 'text-optional': true, 'text-padding': 3
        },
        paint: { 'text-color': dark ? mix(a, '#ffffff', 0.15) : mix(a, '#000000', 0.15), 'text-halo-color': p.halo, 'text-halo-width': 1.5 }
      },
      {
        id: 'result-pins', type: 'circle', source: 'results',
        paint: {
          'circle-color': tintColor(theme), 'circle-radius': ['interpolate', ['linear'], ['zoom'], 8, 4.5, 15, 6.5],
          'circle-stroke-color': chip, 'circle-stroke-width': 2
        }
      },
      {
        id: 'result-hover', type: 'circle', source: 'results', filter: hoverFilter(hovered),
        paint: {
          'circle-color': tintColor(theme), 'circle-radius': ['interpolate', ['linear'], ['zoom'], 8, 7, 15, 9],
          'circle-stroke-color': chip, 'circle-stroke-width': 2.5
        }
      },
      {
        id: 'result-labels', type: 'symbol', source: 'results', minzoom: 12,
        layout: {
          'text-field': ['get', 'name'], 'text-font': ['Noto Sans Medium'], 'text-size': 11.5,
          'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': 0.9,
          'text-justify': 'auto', 'text-max-width': 9, 'text-optional': true, 'text-padding': 2
        },
        paint: { 'text-color': p.text, 'text-halo-color': p.halo, 'text-halo-width': 1.5 }
      },
      {
        id: 'selection-halo', type: 'circle', source: 'selection',
        paint: { 'circle-color': a, 'circle-opacity': 0.18, 'circle-radius': 17, 'circle-stroke-color': a, 'circle-stroke-opacity': 0.3, 'circle-stroke-width': 1 }
      },
      {
        id: 'selection', type: 'circle', source: 'selection',
        paint: { 'circle-color': a, 'circle-radius': 6.5, 'circle-stroke-color': chip, 'circle-stroke-width': 2.5 }
      }
    ];
    return { sources: sources, layers: layers };
  }

  function resultsData(results) {
    return results || { type: 'FeatureCollection', features: [] };
  }

  function selectionData(selected) {
    return {
      type: 'FeatureCollection',
      features: selected ? [{ type: 'Feature', geometry: { type: 'Point', coordinates: selected }, properties: {} }] : []
    };
  }

  // MARK: The style

  var attribution = '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap</a> · <a href="https://protomaps.com">Protomaps</a> · <a href="https://esa-worldcover.org">ESA WorldCover</a>';

  function build(packs, theme, pins, selected, results, hovered) {
    var sources = {}, layers = [];
    packs.forEach(function (pack, i) {
      var id = 'pack' + i;
      sources[id] = {
        type: 'vector', tiles: ['almanac://tiles/' + encodeURIComponent(pack.id) + '/{z}/{x}/{y}.mvt'],
        minzoom: pack.minzoom, maxzoom: pack.maxzoom, bounds: pack.bounds
      };
      if (i === 0) sources[id].attribution = attribution;
      // Later packs are more detailed: their fills cover the overview inside their bounds.
      layers = layers.concat(baseLayers(id, theme, i === 0));
    });
    var o = overlays(theme, pins, selected, results, hovered);
    Object.assign(sources, o.sources);
    return {
      version: 8, sources: sources, layers: layers.concat(o.layers),
      glyphs: 'almanac://fonts/{fontstack}/{range}.pbf',
      sprite: 'almanac://sprites/' + theme
    };
  }

  // MARK: Icons

  // 24-unit glyphs, filled white on the badge.
  var glyphs = {
    cross: 'M10 5.5h4v4.5h4.5v4H14v4.5h-4V14H5.5v-4H10z',
    pill: 'M7.4 16.6a3.3 3.3 0 0 1 0-4.7l4.5-4.5a3.3 3.3 0 0 1 4.7 4.7l-4.5 4.5a3.3 3.3 0 0 1-4.7 0zM9.5 10l4.5 4.5 1.3-1.3a1.6 1.6 0 0 0 0-2.3l-2.2-2.2a1.6 1.6 0 0 0-2.3 0z',
    shield: 'M12 4.5l6.5 2.4v4.8c0 3.7-2.7 6.5-6.5 7.8-3.8-1.3-6.5-4.1-6.5-7.8V6.9z',
    flame: 'M12.3 4c.5 2.8 5.2 4.9 5.2 9.7a5.5 5.5 0 0 1-11 0c0-2.5 1.3-4.1 2.4-5.2.2 1.7 1 2.8 2.1 3.3.3-3.2.2-5 1.3-7.8z',
    house: 'M12 4.8l7.5 6.4h-2.2v7.3h-3.8v-4.5h-3v4.5H6.7v-7.3H4.5z',
    drop: 'M12 4c2.8 3.9 5.4 6.8 5.4 9.9a5.4 5.4 0 0 1-10.8 0C6.6 10.8 9.2 7.9 12 4z',
    basket: 'M4.5 9.5h15l-1.7 8a1.8 1.8 0 0 1-1.8 1.5H8a1.8 1.8 0 0 1-1.8-1.5zM8.3 9.5l2.4-4.3 1.3.7-2 3.6zM15.7 9.5l-2.4-4.3-1.3.7 2 3.6z',
    train: 'M8.5 4.5h7a2.5 2.5 0 0 1 2.5 2.5v7a2.5 2.5 0 0 1-2.5 2.5h-7A2.5 2.5 0 0 1 6 14V7a2.5 2.5 0 0 1 2.5-2.5zM8 7.5v3.5h8V7.5zM9 13a1 1 0 1 0 0 2 1 1 0 1 0 0-2zM15 13a1 1 0 1 0 0 2 1 1 0 1 0 0-2zM8.4 17.2h2l-1.6 2.3h-2zM13.6 17.2h2l1.6 2.3h-2z',
    bus: 'M7.5 4.5h9a2 2 0 0 1 2 2V16a1 1 0 0 1-1 1H17v1.5a1 1 0 0 1-2 0V17H9v1.5a1 1 0 0 1-2 0V17h-.5a1 1 0 0 1-1-1V6.5a2 2 0 0 1 2-2zM7.5 7v4.5h9V7zM8.5 13.2a1 1 0 1 0 0 2 1 1 0 1 0 0-2zM15.5 13.2a1 1 0 1 0 0 2 1 1 0 1 0 0-2z',
    ferry: 'M11 4.5h2v2.5h3v5.2l2.8 1-2.3 5.3H7.5l-2.3-5.3 2.8-1V7h3zM9.8 8.8v2.7l2.2-.8 2.2.8V8.8z',
    plane: 'M12 3.8c.8 0 1.3.9 1.3 1.7v4.4l6.2 3.7v1.9l-6.2-2v3.8l1.9 1.5v1.6L12 19.6l-3.2.8v-1.6l1.9-1.5v-3.8l-6.2 2v-1.9l6.2-3.7V5.5c0-.8.5-1.7 1.3-1.7z',
    tree: 'M12 4l5.2 6.6h-2.6l3.7 4.7h-5.1v3.7h-2.4v-3.7H5.7l3.7-4.7H6.8z',
    columns: 'M12 4.3l7.3 3.7v1.6H4.7V8zM6.2 10.8h2.1v5.6H6.2zM10.95 10.8h2.1v5.6h-2.1zM15.7 10.8h2.1v5.6h-2.1zM5 17.4h14v1.8H5z',
    book: 'M4.8 6.3c2.6-.7 5-.4 6.4.9v11.3c-1.6-1.1-3.9-1.4-6.4-.8zM19.2 6.3c-2.6-.7-5-.4-6.4.9v11.3c1.6-1.1 3.9-1.4 6.4-.8z',
    cap: 'M12 5.5l8.5 3.9-8.5 3.9-8.5-3.9zM7.3 12.1l4.7 2.2 4.7-2.2v3.4c-1.2 1.4-2.9 2.1-4.7 2.1s-3.5-.7-4.7-2.1zM19.3 10v4.6h-1.2V10.6z'
  };

  function ratio() { return Math.max(2, Math.ceil(window.devicePixelRatio || 1)); }

  function canvas(size, r) {
    var c = document.createElement('canvas');
    c.width = c.height = Math.round(size * r);
    var ctx = c.getContext('2d');
    ctx.scale(r, r);
    return { c: c, ctx: ctx };
  }

  // A round badge: category color, white glyph, a ring in the map's land color, and a soft shadow.
  function badge(theme, category, glyph) {
    var size = 21, r = ratio(), d = 16, cx = size / 2;
    var k = canvas(size, r), ctx = k.ctx;
    ctx.shadowColor = theme === 'dark' ? 'rgba(0,0,0,0.55)' : 'rgba(60,40,20,0.22)';
    ctx.shadowBlur = 2; ctx.shadowOffsetY = 0.5;
    ctx.beginPath(); ctx.arc(cx, cx, d / 2 + 1.25, 0, Math.PI * 2);
    ctx.fillStyle = theme === 'dark' ? '#2a2826' : '#ffffff'; ctx.fill();
    ctx.shadowColor = 'transparent';
    ctx.beginPath(); ctx.arc(cx, cx, d / 2, 0, Math.PI * 2);
    ctx.fillStyle = categories[category][theme === 'dark' ? 1 : 0]; ctx.fill();
    ctx.save();
    var s = 0.47;
    ctx.translate(cx - 12 * s, cx - 12 * s); ctx.scale(s, s);
    ctx.fillStyle = theme === 'dark' ? '#fbf8f4' : '#ffffff';
    ctx.fill(new Path2D(glyphs[glyph]), 'evenodd');
    ctx.restore();
    return { data: ctx.getImageData(0, 0, k.c.width, k.c.height), pixelRatio: r };
  }

  // Town and capital markers for small-scale maps.
  function townDot(theme, capital) {
    var size = capital ? 11 : 9, r = ratio(), p = palettes[theme], cx = size / 2;
    var k = canvas(size, r), ctx = k.ctx;
    ctx.beginPath(); ctx.arc(cx, cx, capital ? 3.6 : 2.6, 0, Math.PI * 2);
    ctx.fillStyle = p.halo; ctx.fill();
    ctx.lineWidth = capital ? 1.4 : 1.2; ctx.strokeStyle = p.textSecondary; ctx.stroke();
    if (capital) { ctx.beginPath(); ctx.arc(cx, cx, 1.4, 0, Math.PI * 2); ctx.fillStyle = p.textSecondary; ctx.fill(); }
    return { data: ctx.getImageData(0, 0, k.c.width, k.c.height), pixelRatio: r };
  }

  function image(theme, id) {
    if (id === 'alm-town') return townDot(theme, false);
    if (id === 'alm-capital') return townDot(theme, true);
    var m = /^alm-poi-(\w+)-(\w+)$/.exec(id);
    if (m && categories[m[1]] && glyphs[m[2]]) return badge(theme, m[1], m[2]);
    return null;
  }

  function imageIDs() {
    var ids = { 'alm-town': 1, 'alm-capital': 1 };
    Object.keys(poiKinds).forEach(function (k) { ids['alm-poi-' + poiKinds[k][0] + '-' + poiKinds[k][1]] = 1; });
    return Object.keys(ids);
  }

  // Adds (or recolors, after a theme change) every icon the style uses.
  function installImages(map, theme) {
    imageIDs().forEach(function (id) {
      var img = image(theme, id);
      if (map.hasImage(id)) map.updateImage(id, img.data);
      else map.addImage(id, img.data, { pixelRatio: img.pixelRatio });
    });
  }

  // MARK: Helpers

  function mix(a, b, t) {
    var x = parseInt(a.slice(1), 16), y = parseInt(b.slice(1), 16);
    var c = [16, 8, 0].map(function (s) {
      var u = (x >> s) & 255, v = (y >> s) & 255;
      return Math.round(u + (v - u) * t);
    });
    return '#' + c.map(function (n) { return (n < 16 ? '0' : '') + n.toString(16); }).join('');
  }

  window.almanacStyle = {
    build: build, installImages: installImages, image: image, imageIDs: imageIDs,
    selectionData: selectionData, resultsData: resultsData, hoverFilter: hoverFilter, accent: accent, palettes: palettes
  };
})();
