// S6 reference frames (METAL-PORT.md, sections 4.2 and 5.2): four hubs (fresh, 175k with a question, 350k, closed) as
// hub-height-headless.cjs sets them up, in headless Chrome (ANGLE on Metal), 1728x1117 at DPR 2, one view on each, T = 1000 and
// 5300 ms. The page raises them with main.js hubHeights (first sight, no rise); the question, the beacon, the ring and the sign
// are painter and HUD content and are not in a reference frame of the buildings. Writes spec.json (the hubs, the views) beside
// the PNGs: s6-frame reads it, so both sides draw the same hubs from the same file.
// Files are served from the viz directory through Playwright's router: no HTTP server, no port.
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
const step = Math.floor(houses.length / 4), kinds = [['fresh', 0, true, 0], ['175k-question', 175000, true, 1], ['350k', 350000, true, 0], ['closed', 350000, false, 0]];
const hubs = kinds.map(([name, ctx, open, questions], i) => ({name, building: houses[i * step].id, ctx, open, questions}));
const k = {fresh: 1.5, '175k-question': 2, '350k': 2.4, closed: 1};
const views = hubs.map(h => {   // the hub centred: ground point up by half its raised height
  const b = S.buildings[h.building], s = Math.max(W / 1800, H / 780) * Z, cy = b.ground[1] - wall(b) * k[h.name] / 2;
  return {name: h.name, z: Z, x: b.ground[0] - W / 2 / s, y: cy - H / 2 / s};
});
const spec = {size: [W, H], dpr: DPR, times: TIMES, hubs, list: hubs.map(h => ({building: h.building, ctx: h.ctx, open: h.open})), views};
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
    for (const v of views) for (const T of TIMES) {
      const r = await page.evaluate(([view, T]) => window.shot(view, T), [[v.z, v.x, v.y], T]);
      const file = path.join(out, `${v.name}-${T}.png`);
      fs.writeFileSync(file, Buffer.from(r.png.split(',')[1], 'base64'));
      report.shots.push({file, view: v.name, T, cam: r.cam, size: r.size}); report.renderer = r.renderer;
      console.log('wrote', file, JSON.stringify(r.cam), r.size.join('x'));
    }
  } finally { await browser.close(); }
  fs.writeFileSync(path.join(out, 'ref.json'), JSON.stringify(report, null, 1));
  console.log('renderer', report.renderer, 'errors', report.errors.length);
  if (report.errors.length) { console.log(report.errors.join('\n')); process.exit(1); }
})().catch(e => { console.error(e); process.exit(1); });
