// Builds the map's light and dark styles with a stub config and validates them against the
// MapLibre style spec, plus Almanac's own rules: only the three Noto fontstacks that ship with
// map packs, only almanac:// URLs, and every badge the style names drawn by style.js.
//
//   STYLE_SPEC=/path/to/node_modules/@maplibre/maplibre-gl-style-spec node Scripts/map-style-check.mjs
//
// The spec package isn't an app dependency; without STYLE_SPEC it's looked up from the
// current directory (e.g. after `npm i --no-save @maplibre/maplibre-gl-style-spec` somewhere).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const web = path.join(root, 'Almanac/Maps/Web');
const require = createRequire(path.join(process.cwd(), 'noop.js'));
let spec;
try {
  spec = require(process.env.STYLE_SPEC || '@maplibre/maplibre-gl-style-spec');
} catch {
  console.error('Needs @maplibre/maplibre-gl-style-spec: set STYLE_SPEC or install it (npm i --no-save).');
  process.exit(2);
}

const fonts = new Set(['Noto Sans Regular', 'Noto Sans Medium', 'Noto Sans Italic']);
const context = { window: {}, document: {}, console };
context.window = context;
vm.createContext(context);
for (const file of ['basemaps.js', 'style.js']) {
  vm.runInContext(fs.readFileSync(path.join(web, file), 'utf8') + (file === 'basemaps.js' ? '\nthis.basemaps = basemaps;' : ''), context, { filename: file });
}
const almanacStyle = context.almanacStyle;
const drawn = new Set(almanacStyle.imageIDs());
const packs = [
  { id: 'world', bounds: [-180, -85, 180, 85], minzoom: 0, maxzoom: 6 },
  { id: 'region', bounds: [-84, 41.5, -74, 46.5], minzoom: 0, maxzoom: 15 },
];
const pins = { type: 'FeatureCollection', features: [{ type: 'Feature', geometry: { type: 'Point', coordinates: [-79.4, 43.7] }, properties: { title: 'A' } }] };

const results = {
  type: 'FeatureCollection',
  features: [{ type: 'Feature', geometry: { type: 'Point', coordinates: [-79.39, 43.66] }, properties: { id: 'r1', name: 'B', tint: 'medical' } }],
};

let failed = false;
const fail = (msg) => { failed = true; console.log('  ' + msg); };

// Every literal string reachable from an expression, to find fontstacks, URLs and image ids.
function strings(value, out = []) {
  if (typeof value === 'string') out.push(value);
  else if (Array.isArray(value)) value.forEach((v) => strings(v, out));
  else if (value && typeof value === 'object') Object.values(value).forEach((v) => strings(v, out));
  return out;
}

for (const theme of ['light', 'dark']) {
  console.log(`${theme}:`);
  const style = JSON.parse(JSON.stringify(almanacStyle.build(packs, theme, pins, [-79.38, 43.65], results, 'r1')));
  for (const e of spec.validateStyleMin(style)) fail(e.message);

  for (const layer of style.layers) {
    const layout = layer.layout || {};
    for (const s of strings(layout['text-font'])) {
      if (s.startsWith('Noto') && !fonts.has(s)) fail(`${layer.id}: fontstack "${s}"`);
    }
    if (layout['text-field'] && !layout['text-font']) fail(`${layer.id}: no text-font (defaults to a stack that isn't on disk)`);
    for (const s of strings(layout['icon-image'])) {
      if (s.startsWith('alm-') && s !== 'alm-poi-' && !drawn.has(s)) fail(`${layer.id}: icon "${s}" isn't drawn by style.js`);
    }
  }
  for (const s of strings(style)) {
    if (/^[a-z][a-z0-9+.-]*:\/\//i.test(s) && !s.startsWith('almanac://') && !/openstreetmap\.org|protomaps\.com/.test(s)) {
      fail(`URL outside almanac://: ${s}`);
    }
  }
  console.log(`  ${style.layers.length} layers, ${Object.keys(style.sources).length} sources${failed ? '' : ', OK'}`);
}
process.exit(failed ? 1 : 0);
