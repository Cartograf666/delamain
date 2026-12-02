// S6 reference frames (METAL-PORT.md, sections 4.2 and 5.2): four hubs (fresh, 175k with a question, 350k, closed) as
// hub-height-headless.cjs sets them up, in headless Chrome (ANGLE on Metal), 1728x1117 at DPR 2, one view on each, T = 1000 and
// 5300 ms. The page raises them with main.js hubHeights (first sight, no rise); the question, the beacon, the ring and the sign
// are painter and HUD content and are not in a reference frame of the buildings. Writes spec.json (the hubs, the views) beside
// the PNGs: s6-frame reads it, so both sides draw the same hubs from the same file.
// Each view is framed on the hub's raised bounding box and must survive the camera clamp; spec.json carries that box and the crop (device px)
// that s6-crop.py compares. Files are served from the viz directory through Playwright's router: no HTTP server, no port.
// Usage: NODE_PATH=<playwright node_modules> node viz/saver/tests/s6-capture-ref.cjs <out dir>
const {chromium} = require('playwright');
const fs = require('node:fs'), path = require('node:path');
const viz = path.resolve(__dirname, '../..'), out = path.resolve(process.argv[2] || 'build/s6-ref');
const TYPES = {'.js': 'text/javascript', '.json': 'application/json', '.png': 'image/png', '.html': 'text/html'};
const W = 1728, H = 1117, DPR = 2, TIMES = [1000, 5300], Z = 5;
fs.mkdirSync(out, {recursive: true});

// the hubs: plain-box pad buildings of the scene (the places hubs stand on), 20..60 tall so the cap of the owner tower holds none
const S = JSON.parse(fs.readFileSync(path.join(viz, 'assets/gl/scene.json'))), live = JSON.parse(fs.readFileSync(path.join(viz, 'assets/gl/live-data.json')));
const wall = b => Math.max(0, ...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1]));
const at = (x, y) => S.buildings.reduce((a, b) => Math.hypot(b.ground[0] - x, b.ground[1] - y) < Math.hypot(a.ground[0] - x, a.ground[1] - y) ? b : a, S.buildings[0]);
const plain = b => b.surfaces.filter(f => f.kind === 'roof').length === 1 && Math.max(...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1])) - Math.min(...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1])) <= .05;
const houses = [...new Map(live.pads.map(p => { const b = at(...p.g); return [b.id, b]; })).values()].filter(b => plain(b) && wall(b) >= 20 && wall(b) <= 60);
// Each hub gets a view centred on its raised bounding box. The view must be one the camera clamp leaves alone (the page's clampCamera
// and the port's both would move it otherwise and the hub could fall out of the frame), and the bounding box plus a margin must lie
// inside it: candidates that fail either are not used. The expected factors are asserted against the page's own after the run.
const SW = S.w, SH = S.h, sc = Math.max(W / SW, H / SH) * Z, vw = W / sc, vh = H / sc, MARGIN = 8;   // scene units; sc: css px per unit
const kinds = [['fresh', 0, true, 0, 1.5], ['175k-question', 175000, true, 1, 2], ['350k', 350000, true, 0, 2.4], ['closed', 350000, false, 0, 1]];
// the raised box of a plain building at factor k: every point as it stands, the roof and the equipment up by the wall height x (k - 1)
const box = (b, k) => { const pts = b.surfaces.flatMap(f => f.points); return {x0: Math.min(...pts.map(p => p[0])), x1: Math.max(...pts.map(p => p[0])), y0: Math.min(...pts.map(p => p[1])) - wall(b) * (k - 1), y1: Math.max(...pts.map(p => p[1]))}; };
const viewOf = (b, k) => {
  const r = box(b, k), x = (r.x0 + r.x1) / 2 - vw / 2, y = (r.y0 + r.y1) / 2 - vh / 2;
  return {box: r, x, y, fits: x >= 0 && y >= 0 && x <= SW - vw && y <= SH - vh && r.x1 - r.x0 + 2 * MARGIN <= vw && r.y1 - r.y0 + 2 * MARGIN <= vh};
};
const used = new Set();
const hubs = kinds.map(([name, ctx, open, questions, k], i) => {
  const fit = houses.filter(b => !used.has(b.id) && viewOf(b, k).fits);
  if (fit.length < 4) throw Error(`${name}: only ${fit.length} candidate buildings fit an unclamped view at factor ${k}`);
  const b = fit[Math.floor(fit.length * (i + 0.5) / kinds.length)]; used.add(b.id);
  return {name, building: b.id, ctx, open, questions, k};
});
const views = hubs.map(h => {
  const b = S.buildings[h.building], v = viewOf(b, h.k), px = (x, y) => [(x - v.x) * sc * DPR, (y - v.y) * sc * DPR], m = MARGIN * sc * DPR;
  const [x0, y0] = px(v.box.x0, v.box.y0), [x1, y1] = px(v.box.x1, v.box.y1);
  const crop = [Math.floor(x0 - m), Math.floor(y0 - m), Math.ceil(x1 + m), Math.ceil(y1 + m)];   // device px, the raised box plus the margin
  if (crop[0] < 0 || crop[1] < 0 || crop[2] > W * DPR || crop[3] > H * DPR) throw Error(`${h.name}: the crop ${crop} leaves the frame`);
  return {name: h.name, z: Z, x: v.x, y: v.y, box: v.box, crop};
});
const spec = {size: [W, H], dpr: DPR, times: TIMES, hubs: hubs.map(({k, ...h}) => ({...h, factor: k})), list: hubs.map(h => ({building: h.building, ctx: h.ctx, open: h.open})), views};
fs.writeFileSync(path.join(out, 'spec.json'), JSON.stringify(spec, null, 1));

(async () => {
  const browser = await chromium.launch({headless: true, executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', args: ['--use-angle=metal']});
  const report = {errors: [], shots: [], factors: null};
  try {
    const page = await browser.newPage({viewport: {width: W, height: H}, deviceScaleFactor: DPR, reducedMotion: 'no-preference'});
    page.on('pageerror', e => report.errors.push(String(e)));
    page.on('console', m => { if (m.type() === 'error') report.errors.push(m.text()); });
    await page.route('http://s6.local/**', route => {
      const p = new URL(route.request().url()).pathname;
      const file = p === '/s6-ref.html' ? path.join(__dirname, 's6-ref.html') : path.join(viz, p);
      if (!file.startsWith(viz) || !fs.existsSync(file)) return route.fulfill({status: 404, body: 'not found'});
      return route.fulfill({contentType: TYPES[path.extname(file)] || 'application/octet-stream', body: fs.readFileSync(file)});
    });
    await page.goto('http://s6.local/s6-ref.html');
    await page.waitForFunction(() => window.ready === true, null, {timeout: 60000});
    report.factors = await page.evaluate(([list, now]) => window.hubs(list, now), [spec.list, 1000]);
    console.log('page hub factors', JSON.stringify(report.factors));
    for (const h of hubs) {   // the page's own factor of each hub is the factor the frames were framed for
      const got = new Map(report.factors).get(h.building) ?? 1;
      if (Math.abs(got - h.k) > 1e-9) throw Error(`${h.name}: the page raised building ${h.building} to ${got}, expected ${h.k}`);
    }
    for (const v of views) for (const T of TIMES) {
      const r = await page.evaluate(([view, T]) => window.shot(view, T), [[v.z, v.x, v.y], T]);
      const file = path.join(out, `${v.name}-${T}.png`);
      fs.writeFileSync(file, Buffer.from(r.png.split(',')[1], 'base64'));
      report.shots.push({file, view: v.name, T, cam: r.cam, size: r.size}); report.renderer = r.renderer;
      if (Math.abs(r.cam.x - v.x) > 1e-6 || Math.abs(r.cam.y - v.y) > 1e-6 || Math.abs(r.cam.z - v.z) > 1e-9)   // the clamp left the view alone
        throw Error(`${v.name}: the page clamped the view (${v.x}, ${v.y}, ${v.z}) to (${r.cam.x}, ${r.cam.y}, ${r.cam.z})`);
      console.log('wrote', file, JSON.stringify(r.cam), r.size.join('x'));
    }
  } finally { await browser.close(); }
  fs.writeFileSync(path.join(out, 'ref.json'), JSON.stringify(report, null, 1));
  console.log('renderer', report.renderer, 'errors', report.errors.length);
  if (report.errors.length) { console.log(report.errors.join('\n')); process.exit(1); }
})().catch(e => { console.error(e); process.exit(1); });
