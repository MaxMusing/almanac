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

  var map = null, config = null, theme = 'light', pins = null, selected = null, reduced = false;

  function style() {
    return almanacStyle.build(config.packs, theme, pins, selected);
  }

  // The page's own colors (attribution, the backdrop while tiles load) follow the map's theme,
  // not the media query, so the two can never disagree.
  function applyPageTheme() {
    var root = document.documentElement;
    root.classList.toggle('dark', theme === 'dark');
    root.style.backgroundColor = almanacStyle.palettes[theme].land;
  }

  function selectionData() {
    return almanacStyle.selectionData(selected);
  }

  function create() {
    var view = config.view;
    var maxzoom = config.packs.reduce(function (m, p) { return Math.max(m, p.maxzoom); }, 0);
    map = new maplibregl.Map({
      container: 'map', style: style(), center: [view.lon, view.lat], zoom: view.zoom,
      minZoom: 0, maxZoom: Math.min(maxzoom + 3, 19), attributionControl: false,
      dragRotate: false, pitchWithRotate: false, touchPitch: false, fadeDuration: reduced ? 0 : 200,
      pixelRatio: window.devicePixelRatio || 1
    });
    map.touchZoomRotate.disableRotation();
    map.keyboard.disableRotation();
    map.addControl(new maplibregl.AttributionControl({ compact: true }), 'bottom-right');
    // Badges and town dots are drawn on the page; a full style reload drops them, so they come
    // back here for whichever theme is current.
    map.on('style.load', function () { almanacStyle.installImages(map, theme); });
    // Pins or a selection that arrived while the first style was loading go in now; later
    // styles are built with them.
    map.once('style.load', function () {
      if (pins) map.getSource('pins').setData(pins);
      map.getSource('selection').setData(selectionData());
    });
    map.on('styleimagemissing', function (e) {
      var img = almanacStyle.image(theme, e.id);
      if (img && !map.hasImage(e.id)) map.addImage(e.id, img.data, { pixelRatio: img.pixelRatio });
    });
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

  // Swaps palettes in place: same sources and layer ids, so MapLibre only updates colors and the
  // sprite. Pins, selection and camera stay put and nothing goes blank.
  function setTheme(t) {
    t = t === 'dark' ? 'dark' : 'light';
    if (t === theme) return;
    theme = t;
    applyPageTheme();
    if (!map || !config) return;
    almanacStyle.installImages(map, theme);
    map.setStyle(style(), { diff: true });
  }

  // The web view follows the window's appearance on its own, so the map does too, even if the
  // host doesn't say so.
  var scheme = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)');
  if (scheme && scheme.addEventListener) {
    scheme.addEventListener('change', function (e) { setTheme(e.matches ? 'dark' : 'light'); });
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
      theme = cfg.theme === 'dark' ? 'dark' : 'light';
      reduced = !!cfg.reduced;
      applyPageTheme();
      if (!config.packs.length) return;
      if (!map) create(); else map.setStyle(style(), { diff: true });
    },
    setTheme: setTheme,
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
