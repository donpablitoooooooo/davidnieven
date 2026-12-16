// Mappa 3D offline di Ski Like.
// Legge tutto da file locali serviti dall'app sullo schema skimap://local/…
//   /area/<id>/meta.json          descrizione dell'area (vedi AreaMeta in AreaStore.swift)
//   /area/<id>/dem/{z}/{x}/{y}.*  terreno (Terrarium: Mapterhorn o Terrain Tiles AWS)
//   /area/<id>/pistes.geojson     piste e impianti (OSM)
//   /area/<id>/landcover.geojson  boschi, ghiacciai, acqua, roccia (OSM)
//   /area/<id>/labels.geojson     cime e paesi (OSM)
//   /tmp/<file>.geojson           traccia della giornata (facoltativa)
// Parametri: ?area=<id>&track=<file>&mode=3d|2d&root=<schema://host>
(function () {
  'use strict';

  const EMPTY = { type: 'FeatureCollection', features: [] };
  const params = new URLSearchParams(location.search);
  const areaId = params.get('area');
  const trackFile = params.get('track');
  // Gli URL delle tile devono essere assoluti; con uno schema personalizzato location.origin può essere "null"
  const root = params.get('root') || (location.protocol + '//' + location.host);

  // I nomi si disegnano con i font del telefono: nessun file di font da scaricare
  const FONT = ['sans-serif'];
  const FONT_BOLD = ['Helvetica Neue Bold'];

  function post(msg) {
    try { window.webkit.messageHandlers.skimap.postMessage(String(msg)); } catch (e) { console.log(msg); }
  }
  function status(text) {
    const el = document.getElementById('status');
    el.textContent = text || '';
    el.style.display = text ? 'block' : 'none';
  }
  window.onerror = function (m, src, line) { post('JS error: ' + m + ' @' + line); };

  async function getJSON(url, fallback) {
    try {
      const r = await fetch(url);
      if (!r.ok) throw new Error(url + ' → ' + r.status);
      return await r.json();
    } catch (e) {
      if (fallback !== undefined) return fallback;
      throw e;
    }
  }

  const DIFFICULTY_COLOR = ['match', ['get', 'difficulty'],
    'novice', '#2e9e4f',
    'easy', '#1f6fd1',
    'intermediate', '#d62828',
    'advanced', '#111111',
    ['expert', 'freeride', 'extreme'], '#f08c00',
    '#7b2cbf'];

  const HALO = { 'text-halo-color': 'rgba(255,255,255,0.92)', 'text-halo-width': 1.6, 'text-halo-blur': 0.3 };

  function buildStyle(meta, base) {
    const dem = {
      type: 'raster-dem',
      tiles: [base + '/' + (meta.demPath || 'dem/{z}/{x}/{y}.png')],
      tileSize: meta.demTileSize || 256,
      encoding: 'terrarium',
      minzoom: meta.demMinZoom, maxzoom: meta.demMaxZoom, bounds: meta.bounds,
      attribution: meta.demAttribution || 'Terreno: Terrain Tiles (Mapzen/AWS)'
    };
    const sources = {
      dem: dem,
      hillshade: Object.assign({}, dem),
      land: { type: 'geojson', data: EMPTY },
      pistes: { type: 'geojson', data: EMPTY, attribution: '© OpenStreetMap contributors' },
      labels: { type: 'geojson', data: EMPTY },
      track: { type: 'geojson', data: EMPTY }
    };
    const layers = [
      { id: 'background', type: 'background', paint: { 'background-color': '#f3f6f9' } },
      { id: 'forest', type: 'fill', source: 'land', filter: ['==', ['get', 'kind'], 'forest'],
        paint: { 'fill-color': '#5f8f5a', 'fill-opacity': 0.5 } },
      { id: 'rock', type: 'fill', source: 'land', filter: ['==', ['get', 'kind'], 'rock'],
        paint: { 'fill-color': '#b3aca3', 'fill-opacity': 0.45 } },
      { id: 'glacier', type: 'fill', source: 'land', filter: ['==', ['get', 'kind'], 'glacier'],
        paint: { 'fill-color': '#d9ecfb', 'fill-opacity': 0.8 } },
      { id: 'water', type: 'fill', source: 'land', filter: ['==', ['get', 'kind'], 'water'],
        paint: { 'fill-color': '#7fb3e0' } }
    ];
    layers.push(
      { id: 'hillshade', type: 'hillshade', source: 'hillshade',
        paint: {
          'hillshade-method': 'igor',
          'hillshade-exaggeration': 0.75,
          'hillshade-shadow-color': '#2b3a4a',
          'hillshade-highlight-color': '#ffffff',
          'hillshade-accent-color': '#3d4f61'
        } },
      { id: 'pistes-casing', type: 'line', source: 'pistes', filter: ['==', ['get', 'kind'], 'piste'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#ffffff', 'line-width': ['interpolate', ['linear'], ['zoom'], 11, 2.5, 15, 7], 'line-opacity': 0.9 } },
      { id: 'pistes', type: 'line', source: 'pistes', filter: ['==', ['get', 'kind'], 'piste'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': DIFFICULTY_COLOR, 'line-width': ['interpolate', ['linear'], ['zoom'], 11, 1.5, 15, 4.5] } },
      { id: 'lifts', type: 'line', source: 'pistes', filter: ['==', ['get', 'kind'], 'lift'],
        paint: { 'line-color': '#1d1d1d', 'line-width': ['interpolate', ['linear'], ['zoom'], 11, 1.2, 15, 2.5],
                 'line-dasharray': [3, 1.5] } },
      { id: 'track-lift', type: 'line', source: 'track', filter: ['==', ['get', 'phase'], 'lift'],
        paint: { 'line-color': '#ffffff', 'line-width': 3, 'line-dasharray': [2, 1.5] } },
      { id: 'track-casing', type: 'line', source: 'track', filter: ['==', ['get', 'phase'], 'downhill'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#5a4a00', 'line-width': 7, 'line-opacity': 0.5 } },
      { id: 'track', type: 'line', source: 'track', filter: ['==', ['get', 'phase'], 'downhill'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#ffd400', 'line-width': 4.5 } },
      // Nomi: piste e impianti lungo la linea, cime e paesi come punti
      { id: 'piste-names', type: 'symbol', source: 'pistes', minzoom: 13,
        filter: ['all', ['==', ['get', 'kind'], 'piste'], ['has', 'name']],
        layout: { 'symbol-placement': 'line', 'text-field': ['get', 'name'], 'text-font': FONT,
                  'text-size': 11, 'symbol-spacing': 300, 'text-max-angle': 35, 'text-pitch-alignment': 'viewport' },
        paint: Object.assign({ 'text-color': DIFFICULTY_COLOR }, HALO) },
      { id: 'lift-names', type: 'symbol', source: 'pistes', minzoom: 12.5,
        filter: ['all', ['==', ['get', 'kind'], 'lift'], ['has', 'name']],
        layout: { 'symbol-placement': 'line', 'text-field': ['get', 'name'], 'text-font': FONT,
                  'text-size': 11, 'symbol-spacing': 400, 'text-pitch-alignment': 'viewport' },
        paint: Object.assign({ 'text-color': '#1d1d1d' }, HALO) },
      { id: 'peaks', type: 'symbol', source: 'labels', filter: ['==', ['get', 'kind'], 'peak'],
        layout: { 'text-field': ['case', ['has', 'ele'],
                    ['format', '▲ ', {}, ['get', 'name'], {}, '\n' , {}, ['concat', ['to-string', ['get', 'ele']], ' m'], { 'font-scale': 0.85 }],
                    ['concat', '▲ ', ['get', 'name']]],
                  'text-font': FONT_BOLD, 'text-size': 12, 'text-anchor': 'bottom', 'text-offset': [0, -0.2],
                  'symbol-sort-key': ['-', 0, ['coalesce', ['get', 'ele'], 0]] },
        paint: Object.assign({ 'text-color': '#3b2a1a' }, HALO) },
      { id: 'places', type: 'symbol', source: 'labels', filter: ['==', ['get', 'kind'], 'place'],
        layout: { 'text-field': ['get', 'name'], 'text-font': FONT_BOLD,
                  'text-size': ['match', ['get', 'rank'], 'town', 15, 'village', 13, 11] },
        paint: Object.assign({ 'text-color': '#222' }, HALO) }
    );
    return {
      version: 8,
      sources: sources,
      layers: layers,
      terrain: { source: 'dem', exaggeration: 1.3 },
      sky: {
        'sky-color': '#7fb8ec',
        'horizon-color': '#e8f1fa',
        'fog-color': '#ffffff',
        'sky-horizon-blend': 0.5,
        'horizon-fog-blend': 0.6,
        'fog-ground-blend': 0.15
      }
    };
  }

  function boundsOf(geojson) {
    let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
    const visit = (c) => {
      if (typeof c[0] === 'number') {
        w = Math.min(w, c[0]); e = Math.max(e, c[0]); s = Math.min(s, c[1]); n = Math.max(n, c[1]);
      } else c.forEach(visit);
    };
    geojson.features.forEach((f) => visit(f.geometry.coordinates));
    return isFinite(w) ? [[w, s], [e, n]] : null;
  }

  async function main() {
    if (!areaId) { status('Nessuna area'); return; }
    status('Carico la mappa…');
    const base = root + '/area/' + encodeURIComponent(areaId);
    const meta = await getJSON(base + '/meta.json');
    const [pistes, land, labels, track] = await Promise.all([
      getJSON(base + '/pistes.geojson', EMPTY),
      getJSON(base + '/landcover.geojson', EMPTY),
      getJSON(base + '/labels.geojson', EMPTY),
      trackFile ? getJSON(root + '/tmp/' + encodeURIComponent(trackFile), EMPTY) : Promise.resolve(EMPTY)
    ]);

    const [w, s, e, n] = meta.bounds;
    const pad = 0.005;
    const map = new maplibregl.Map({
      container: 'map',
      style: buildStyle(meta, base),
      bounds: [[w, s], [e, n]],
      maxBounds: [[w - pad, s - pad], [e + pad, n + pad]],
      minZoom: Math.max(meta.demMinZoom - 1, 0),
      maxZoom: 17,
      maxPitch: 80,
      attributionControl: { compact: true },
      canvasContextAttributes: { antialias: true }
    });
    window.skimap = map;
    map.addControl(new maplibregl.NavigationControl({ visualizePitch: true }), 'top-right');
    map.addControl(new maplibregl.ScaleControl({ unit: 'metric' }), 'bottom-right');
    if (track.features.length) document.getElementById('legend').classList.add('with-track');

    map.on('error', (ev) => post('map error: ' + (ev.error && ev.error.message)));

    map.on('load', () => {
      map.getSource('land').setData(land);
      map.getSource('pistes').setData(pistes);
      map.getSource('labels').setData(labels);
      map.getSource('track').setData(track);
      // Inquadra la traccia se c'è, altrimenti l'area
      const focus = boundsOf(track) || [[w, s], [e, n]];
      window.setMode3D(params.get('mode') !== '2d', 0, focus);
      status('');
      post('ready');
    });

    // Tocco su una pista o un impianto: nome e difficoltà
    const NAMES = { novice: 'verde', easy: 'blu', intermediate: 'rossa', advanced: 'nera', expert: 'esperti', freeride: 'freeride' };
    map.on('click', (ev) => {
      const hits = map.queryRenderedFeatures([[ev.point.x - 8, ev.point.y - 8], [ev.point.x + 8, ev.point.y + 8]],
        { layers: ['pistes', 'lifts'] });
      if (!hits.length) return;
      const p = hits[0].properties;
      const label = p.kind === 'lift'
        ? (p.name || 'Impianto') + (p.liftType ? ' · ' + p.liftType.replace('_', ' ') : '')
        : (p.name || 'Pista') + (p.difficulty ? ' · ' + (NAMES[p.difficulty] || p.difficulty) : '');
      new maplibregl.Popup({ closeButton: false, offset: 8 }).setLngLat(ev.lngLat).setText(label).addTo(map);
    });

    // Chiamata anche dall'app (pulsante 2D/3D)
    window.setMode3D = function (on, duration, focus) {
      map.setTerrain(on ? { source: 'dem', exaggeration: 1.3 } : null);
      const opts = { padding: 40, pitch: on ? 60 : 0, bearing: on ? map.getBearing() : 0,
                     duration: duration === undefined ? 800 : duration };
      if (focus) map.fitBounds(focus, opts);
      else map.easeTo({ pitch: opts.pitch, bearing: opts.bearing, duration: opts.duration });
    };
  }

  main().catch((e) => { status('Errore: ' + e.message); post('load failed: ' + e.message); });
})();
