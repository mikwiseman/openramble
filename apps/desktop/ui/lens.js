// The refracting rim for .glass elements. Chromium only, so WebView2 only: WebKitGTK ignores
// an SVG filter in backdrop-filter, and the solid classes in glass.css switch the glass off there.
// No dependencies and no network: the displacement map is built in memory as a data URL.
//
//   import { watchGlass } from './lens.js';
//   watchGlass();            // once, after the first render
//
// What it draws: under the outer band of each element the page is sampled from nearer the centre,
// so what lies beneath the rim looks bent inward. The middle is left alone, so labels stay readable.
// In the map, red moves x and blue moves y; 128 means "do not move".

const SVG = 'http://www.w3.org/2000/svg';
const filters = new Map();      // "w x h r" -> filter id, shared by elements of the same size
let defs = null;
let observer = null;

function off() {
  const c = document.documentElement.classList;
  return c.contains('solid') || c.contains('is-linux') || c.contains('is-win10') ||
    matchMedia('(prefers-reduced-transparency: reduce)').matches ||
    matchMedia('(prefers-contrast: more)').matches;
}

function host() {
  if (defs) return defs;
  const svg = document.createElementNS(SVG, 'svg');
  svg.setAttribute('width', '0');
  svg.setAttribute('height', '0');
  svg.setAttribute('aria-hidden', 'true');
  svg.style.position = 'absolute';
  defs = document.createElementNS(SVG, 'defs');
  svg.appendChild(defs);
  document.body.appendChild(svg);
  return defs;
}

function mapUrl(w, h, r, band) {
  const inner = Math.max(0, r - band);
  const svg =
    `<svg xmlns="${SVG}" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}"><defs>` +
    `<linearGradient id="x" x1="1" y1="0" x2="0" y2="0"><stop offset="0" stop-color="#000"/><stop offset="1" stop-color="#f00"/></linearGradient>` +
    `<linearGradient id="y" x1="0" y1="1" x2="0" y2="0"><stop offset="0" stop-color="#000"/><stop offset="1" stop-color="#00f"/></linearGradient>` +
    `<filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="${band * 0.42}"/></filter></defs>` +
    `<rect width="${w}" height="${h}" fill="rgb(128,0,128)"/>` +
    `<rect width="${w}" height="${h}" rx="${r}" fill="#000"/>` +
    `<rect width="${w}" height="${h}" rx="${r}" fill="url(#x)"/>` +
    `<rect width="${w}" height="${h}" rx="${r}" fill="url(#y)" style="mix-blend-mode:screen"/>` +
    `<rect x="${band}" y="${band}" width="${w - 2 * band}" height="${h - 2 * band}" rx="${inner}" fill="rgb(128,0,128)" filter="url(#soft)"/></svg>`;
  return 'data:image/svg+xml;utf8,' + encodeURIComponent(svg);
}

function filterFor(w, h, r) {
  const key = `${w}x${h}r${r}`;
  if (filters.has(key)) return filters.get(key);
  const band = Math.max(5, Math.min(14, Math.min(w, h) * 0.2));   // width of the bent rim
  const id = `lens-${filters.size}`;
  const f = document.createElementNS(SVG, 'filter');
  f.setAttribute('id', id);
  f.setAttribute('x', '0'); f.setAttribute('y', '0');
  f.setAttribute('width', '100%'); f.setAttribute('height', '100%');
  f.setAttribute('color-interpolation-filters', 'sRGB');
  const img = document.createElementNS(SVG, 'feImage');
  img.setAttribute('href', mapUrl(w, h, r, band));
  img.setAttribute('x', '0'); img.setAttribute('y', '0');
  img.setAttribute('width', String(w)); img.setAttribute('height', String(h));
  img.setAttribute('result', 'map');
  const disp = document.createElementNS(SVG, 'feDisplacementMap');
  disp.setAttribute('in', 'SourceGraphic'); disp.setAttribute('in2', 'map');
  disp.setAttribute('scale', String(band * 3));                    // strongest shift is 1.5 bands
  disp.setAttribute('xChannelSelector', 'R'); disp.setAttribute('yChannelSelector', 'B');
  f.append(img, disp);
  host().appendChild(f);
  filters.set(key, id);
  return id;
}

/** Give one element its lens, or take it away when glass is off or the element is too small. */
export function lens(el) {
  if (off()) return void el.style.removeProperty('--lens');       // nothing to measure
  const w = el.offsetWidth, h = el.offsetHeight;
  const raw = getComputedStyle(el).borderTopLeftRadius;
  let r = parseFloat(raw) || 0;
  if (raw.includes('%')) r = Math.min(w, h) * r / 100;
  r = Math.round(Math.min(r, Math.min(w, h) / 2));
  if (el.dataset.lens === '0' || w < 28 || h < 28 || r < 6) {
    el.style.removeProperty('--lens');
    return;
  }
  el.style.setProperty('--lens', `url(#${filterFor(w, h, r)})`);
}

/** Lens every .glass under root, and again whenever one changes size. Call once. */
export function watchGlass(root = document) {
  observer ??= new ResizeObserver(entries => { for (const e of entries) lens(e.target); });
  // Being observed, an element is measured at once, and again when its page is shown.
  const all = () => root.querySelectorAll('.glass').forEach(el => observer.observe(el));
  (document.fonts ? document.fonts.ready : Promise.resolve()).then(all);
  return all;   // call the returned function after adding glass elements later
}
