// Almanac's offline map. Every request goes through the app's almanac-map:// scheme, so the
// page works with no network at all.
(function () {
  'use strict';

  var post = function (m) {
    if (window.webkit && webkit.messageHandlers.almanac) webkit.messageHandlers.almanac.postMessage(m);
  };

  // MapLibre's worker can't reach custom schemes, so tile, glyph and sprite requests are
  // fetched here on the page and handed over.
  maplibregl.addProtocol('almanac', function (params, abort) {
    var url = params.url.replace('almanac://', 'almanac-map://app/');
    return fetch(url, { signal: abort.signal }).then(function (r) {
      if (r.status === 204) return { data: new ArrayBuffer(0) };
      if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + url);
      if (params.type === 'json') return r.json().then(function (d) { return { data: d }; });
      if (params.type === 'string') return r.text().then(function (d) { return { data: d }; });
      return r.arrayBuffer().then(function (d) { return { data: d }; });
    });
  });

  // Protomaps' flavors, tuned to Almanac's neutral surfaces with a quiet blue for water.
  var flavors = {
    light: Object.assign({}, basemaps.namedFlavor('light'), {
      background: '#f3f1ed', earth: '#f3f1ed', water: '#c7d8e2', ocean_label: '#6b8799',
      park_a: '#e2e8dc', park_b: '#d3e0cc', wood_a: '#e1e7da', wood_b: '#d4dfcd',
      scrub_a: '#e4e8dd', scrub_b: '#d9e2d2', glacier: '#f7f7f7', sand: '#ece8de', beach: '#efe9d9',
      hospital: '#efe3e1', school: '#ede7df', industrial: '#e6e6e6', aerodrome: '#e7e7ea', zoo: '#e1e8e1',
      buildings: '#e2dfda', boundaries: '#b8b3ad', city_label: '#3d3d3d', city_label_halo: '#f3f1ed',
      subplace_label: '#7d7d7d', subplace_label_halo: '#f3f1ed', state_label: '#a29e98', state_label_halo: '#f3f1ed',
      country_label: '#8a857e'
    }),
    dark: Object.assign({}, basemaps.namedFlavor('dark'), {
      background: '#1d1d1d', earth: '#232323', water: '#17222b', ocean_label: '#5f7a8c',
      park_a: '#25292a', park_b: '#262d2a', wood_a: '#252a27', wood_b: '#262d28', buildings: '#2c2c2c',
      city_label: '#d6d6d6', city_label_halo: '#1d1d1d', subplace_label: '#8a8a8a', subplace_label_halo: '#1d1d1d',
      boundaries: '#4a4a4a'
    })
  };
  var accent = { light: '#c75238', dark: '#eb7a59' };

  var map = null, config = null, theme = 'light', pins = null, selected = null, reduced = false;
  var attribution = '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap</a> · <a href="https://protomaps.com">Protomaps</a>';

  function style() {
    var flavor = flavors[theme];
    var sources = {}, layers = [];
    config.packs.forEach(function (pack, i) {
      var id = 'pack' + i;
      sources[id] = {
        type: 'vector', tiles: ['almanac://tiles/' + encodeURIComponent(pack.id) + '/{z}/{x}/{y}.mvt'],
        minzoom: pack.minzoom, maxzoom: pack.maxzoom, bounds: pack.bounds, attribution: i === 0 ? attribution : undefined
      };
      // Later packs are more detailed: their fills cover the overview inside their bounds.
      basemaps.layers(id, flavor, { lang: 'en' }).forEach(function (layer) {
        if (i > 0 && layer.type === 'background') return;
        layer.id = id + ':' + layer.id;
        layers.push(layer);
      });
    });
    return {
      version: 8, sources: sources, layers: layers,
      glyphs: 'almanac://fonts/{fontstack}/{range}.pbf',
      sprite: 'almanac://sprites/' + theme
    };
  }

  function addOverlays() {
    var color = accent[theme];
    var halo = theme === 'dark' ? '#212121' : '#ffffff';
    map.addSource('pins', {
      type: 'geojson', data: pins || { type: 'FeatureCollection', features: [] },
      cluster: true, clusterRadius: 36, clusterMaxZoom: 11
    });
    map.addLayer({
      id: 'pin-clusters', type: 'circle', source: 'pins', filter: ['has', 'point_count'],
      paint: {
        'circle-color': color, 'circle-opacity': 0.9, 'circle-stroke-color': halo, 'circle-stroke-width': 2,
        'circle-radius': ['step', ['get', 'point_count'], 11, 10, 14, 50, 18]
      }
    });
    map.addLayer({
      id: 'pin-count', type: 'symbol', source: 'pins', filter: ['has', 'point_count'],
      layout: { 'text-field': ['get', 'point_count_abbreviated'], 'text-font': ['Noto Sans Medium'], 'text-size': 11 },
      paint: { 'text-color': '#ffffff' }
    });
    map.addLayer({
      id: 'pins', type: 'circle', source: 'pins', filter: ['!', ['has', 'point_count']],
      paint: { 'circle-color': color, 'circle-radius': 5.5, 'circle-stroke-color': halo, 'circle-stroke-width': 2 }
    });
    map.addLayer({
      id: 'pin-labels', type: 'symbol', source: 'pins', filter: ['!', ['has', 'point_count']], minzoom: 9,
      layout: {
        'text-field': ['get', 'title'], 'text-font': ['Noto Sans Medium'], 'text-size': 11,
        'text-offset': [0, 1.1], 'text-anchor': 'top', 'text-max-width': 9, 'text-optional': true
      },
      paint: { 'text-color': color, 'text-halo-color': halo, 'text-halo-width': 1.5 }
    });
    map.addSource('selection', { type: 'geojson', data: selectionData() });
    map.addLayer({
      id: 'selection-halo', type: 'circle', source: 'selection',
      paint: { 'circle-color': color, 'circle-opacity': 0.18, 'circle-radius': 18 }
    });
    map.addLayer({
      id: 'selection', type: 'circle', source: 'selection',
      paint: { 'circle-color': color, 'circle-radius': 7, 'circle-stroke-color': halo, 'circle-stroke-width': 2.5 }
    });
  }

  function selectionData() {
    return {
      type: 'FeatureCollection',
      features: selected ? [{ type: 'Feature', geometry: { type: 'Point', coordinates: selected }, properties: {} }] : []
    };
  }

  function create() {
    var view = config.view;
    var maxzoom = config.packs.reduce(function (m, p) { return Math.max(m, p.maxzoom); }, 0);
    map = new maplibregl.Map({
      container: 'map', style: style(), center: [view.lon, view.lat], zoom: view.zoom,
      minZoom: 0, maxZoom: Math.min(maxzoom + 3, 19), attributionControl: false,
      dragRotate: false, pitchWithRotate: false, touchPitch: false, fadeDuration: reduced ? 0 : 200
    });
    map.touchZoomRotate.disableRotation();
    map.keyboard.disableRotation();
    map.addControl(new maplibregl.AttributionControl({ compact: true }), 'bottom-right');
    map.on('style.load', addOverlays);
    map.on('error', function (e) {
      post({ type: 'log', message: String((e.error && e.error.message) || e.error || 'map error') });
    });
    map.on('moveend', function () {
      var c = map.getCenter();
      post({ type: 'move', lon: c.lng, lat: c.lat, zoom: map.getZoom() });
    });
    map.on('click', onClick);
    ['pins', 'pin-clusters'].forEach(function (layer) {
      map.on('mouseenter', layer, function () { map.getCanvas().style.cursor = 'pointer'; });
      map.on('mouseleave', layer, function () { map.getCanvas().style.cursor = ''; });
    });
  }

  function onClick(e) {
    var hits = map.queryRenderedFeatures(e.point, { layers: ['pin-clusters', 'pins'] });
    if (hits.length) {
      var f = hits[0];
      if (f.properties.cluster_id !== undefined) {
        map.getSource('pins').getClusterExpansionZoom(f.properties.cluster_id).then(function (z) {
          map.easeTo({ center: f.geometry.coordinates, zoom: z, duration: reduced ? 0 : 300 });
        });
        return;
      }
      post({ type: 'article', archiveID: f.properties.archiveID, path: f.properties.path });
      return;
    }
    var labels = map.queryRenderedFeatures([[e.point.x - 6, e.point.y - 6], [e.point.x + 6, e.point.y + 6]]).filter(function (f) {
      return f.layer.type === 'symbol' && f.properties && f.properties.name &&
        ['places', 'pois', 'water', 'earth', 'landuse'].indexOf(f.sourceLayer) >= 0;
    });
    if (labels.length) {
      var l = labels[0];
      var at = l.geometry.type === 'Point' ? l.geometry.coordinates : [e.lngLat.lng, e.lngLat.lat];
      post({
        type: 'place', name: l.properties['name:en'] || l.properties.name, kind: l.properties.kind || l.sourceLayer,
        lon: at[0], lat: at[1], population: l.properties.population || 0
      });
      return;
    }
    post({ type: 'clear' });
  }

  // Trackpad pinch arrives as WebKit gesture events, which MapLibre doesn't handle.
  var gesture = null;
  document.addEventListener('gesturestart', function (e) {
    e.preventDefault();
    if (!map) return;
    gesture = { zoom: map.getZoom(), around: map.unproject([e.clientX, e.clientY]) };
  });
  document.addEventListener('gesturechange', function (e) {
    e.preventDefault();
    if (!map || !gesture) return;
    map.zoomTo(gesture.zoom + Math.log2(e.scale), { around: gesture.around, duration: 0 });
  });
  document.addEventListener('gestureend', function (e) { e.preventDefault(); gesture = null; });

  window.almanacMap = {
    configure: function (cfg) {
      config = cfg;
      theme = cfg.theme;
      reduced = !!cfg.reduced;
      if (!config.packs.length) return;
      if (!map) create(); else map.setStyle(style(), { diff: false });
    },
    setTheme: function (t) {
      if (t === theme) return;
      theme = t;
      if (map) map.setStyle(style(), { diff: false });
    },
    setPins: function (geojson) {
      pins = geojson;
      if (map && map.getSource('pins')) map.getSource('pins').setData(pins);
    },
    select: function (lonLat) {
      selected = lonLat;
      if (map && map.getSource('selection')) map.getSource('selection').setData(selectionData());
    },
    flyTo: function (lon, lat, zoom) {
      if (!map) return;
      var options = { center: [lon, lat], zoom: zoom, essential: true };
      if (reduced) map.jumpTo(options); else map.flyTo(Object.assign(options, { duration: 900, curve: 1.3 }));
    },
    zoomBy: function (d) {
      if (map) map.easeTo({ zoom: map.getZoom() + d, duration: reduced ? 0 : 200 });
    }
  };

  post({ type: 'ready' });
})();
