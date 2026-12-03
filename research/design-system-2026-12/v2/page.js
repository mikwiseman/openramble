// ?theme=light|dark forces a theme (for screenshots); otherwise the page follows the viewer.
const T = new URLSearchParams(location.search).get('theme'); if (T) document.documentElement.dataset.theme = T;
// the specimens are live: switches flip, the segmented control chooses
document.addEventListener('click', e => {
  const t = e.target.closest('.tog'); if (t && !t.disabled) t.setAttribute('aria-checked', t.getAttribute('aria-checked') !== 'true');
  const s = e.target.closest('.seg button'); if (s) for (const b of s.parentNode.children) b.setAttribute('aria-pressed', b === s);
});

// measured contrast: each swatch prints its own colour and its ratio against the page, in the current theme
(function () {
  const cs = getComputedStyle(document.documentElement);
  const rgb = v => { const c = document.createElement('canvas').getContext('2d'); c.fillStyle = v; c.fillRect(0, 0, 1, 1); return [...c.getImageData(0, 0, 1, 1).data].slice(0, 3); };
  const lum = ([r, g, b]) => { const f = x => (x /= 255) <= .03928 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4; return .2126 * f(r) + .7152 * f(g) + .0722 * f(b); };
  const hex = a => '#' + a.map(x => x.toString(16).padStart(2, '0')).join('').toUpperCase();
  const page = lum(rgb(cs.getPropertyValue('--page').trim()));
  for (const li of document.querySelectorAll('.swatches li')) {
    const v = cs.getPropertyValue(li.dataset.v).trim(), c = rgb(v), l = lum(c), r = (Math.max(l, page) + .05) / (Math.min(l, page) + .05);
    li.style.setProperty('--c', v); const em = document.createElement('em');
    em.textContent = hex(c) + (li.dataset.v === '--page' ? '' : ' · ' + r.toFixed(1) + ' : 1'); li.appendChild(em);
  }
})();

// the live block. press and it listens at once: a tap keeps listening until the next press, a hold stops when you let go.
// holding space is the same hold (the key you would hold on a Mac); enter on the focused block toggles.
// after stop, as in the app: half a second with no colour while the blocks pack away, then kept, then ready.
// only a change of state is announced; the running clock is not.
(function () {
  const SENT = "The deploy passed. Let’s ship the menu bar fix on Monday.".split(' ');
  const $ = id => document.getElementById(id);
  const rec = $('rec'), sky = $('sky'), words = $('words'), name = $('sname'), help = $('phelp'), clock = $('pclock'), done = $('pdone'),
    said = $('said'), key = $('key'), play = $('play');
  if (!rec) return;
  const COLS = 5, ROWS = 5, HOLD = 350, STAY = 180, MIC = 180, QUIET = 500, KEPT = 1500;
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  // five columns, the bottom block of each always standing: the resting row
  const cells = [];
  for (let c = 0; c < COLS; c++) { const u = document.createElement('u'); cells.push([]);
    for (let r = 0; r < ROWS; r++) { const b = document.createElement('i'); if (!r) b.className = 'on'; u.appendChild(b); cells[c].push(b); } sky.appendChild(u); }
  const lv = Array(COLS).fill(1), since = cells.map(col => col.map(() => -1e9));
  // the skyline rule: a block that appears stays at least 180 ms, and one that leaves stays away 180 ms. a column only changes at its top
  const grow = (c, want, now) => {
    while (lv[c] < want && now - since[c][lv[c]] >= STAY) { cells[c][lv[c]].classList.add('on'); since[c][lv[c]] = now; lv[c]++; }
    while (lv[c] > want && now - since[c][lv[c] - 1] >= STAY) { lv[c]--; cells[c][lv[c]].classList.remove('on'); since[c][lv[c]] = now; } };
  const flat = c => { cells[c].forEach((b, r) => b.classList.toggle('on', !r)); lv[c] = 1; since[c].fill(-1e9); };
  let tick = null, after = [], t0 = 0, downAt = 0, mode = 'ready', heard = 0, held = false, seen = false, secs = -1;
  const later = (f, ms) => after.push(setTimeout(f, ms));
  const tell = text => { said.textContent = ''; setTimeout(() => { said.textContent = text; }, 50); };
  // the state line: [sign] name [clock]. the help stands in the words' place only until the first take
  const show = (n, { sign = false, clockOn = false } = {}) => { name.textContent = n; done.hidden = !sign; clock.hidden = !clockOn; };
  const say = n => { words.textContent = ''; if (!n) return;
    if (mode !== 'listening') { words.textContent = SENT.slice(0, n).join(' '); return; }
    const k = Math.max(0, n - 2); words.append(SENT.slice(0, k).join(' ') + (k ? ' ' : '')); const s = document.createElement('span'); s.className = 'heard'; s.textContent = SENT.slice(k, n).join(' '); words.append(s); };
  // a made-up voice: a word every 400 ms, one breath after the first sentence, then silence
  const speaking = ms => { const w = ms / 400; return w < SENT.length + .5 && !(w > 3 && w < 4.4); };
  function step() {
    const now = performance.now(), ms = now - t0, s = Math.floor(ms / 1000);
    sky.classList.toggle('wait', ms < MIC);                                   // grey until the microphone is live
    const loud = ms > MIC && speaking(ms - MIC);
    for (let c = 0; c < COLS; c++) grow(c, loud ? 1 + Math.round(Math.random() * (ROWS - 1) * (.35 + .65 * Math.sin((c + 1) / (COLS + 1) * Math.PI))) : 1, now);
    const w = (ms - MIC) / 400, n = Math.max(0, Math.min(SENT.length, Math.floor(w > 4.4 ? w - 1.4 : Math.min(w, 3)))); if (n !== heard) { heard = n; say(n); }
    if (s !== secs) { secs = s; clock.textContent = Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); } }
  function listen() {
    after.forEach(clearTimeout); after = []; clearInterval(tick);
    mode = 'listening'; t0 = performance.now(); heard = 0; secs = -1;
    rec.classList.add('is-on'); rec.setAttribute('aria-label', 'stop');
    sky.classList.add('wait'); for (let c = 0; c < COLS; c++) flat(c);
    help.hidden = true; say(0); show('listening', { clockOn: true }); step(); tell('listening');
    tick = setInterval(step, still.matches ? 250 : 40); }
  function stop() {
    clearInterval(tick); tick = null; mode = 'quiet'; downAt = 0;
    rec.classList.remove('is-on'); rec.setAttribute('aria-label', 'record');
    if (heard < 3) heard = SENT.length; say(heard);                         // the last words land in ink
    sky.classList.add('wait'); show('');                                     // no colour, no word
    for (let c = COLS - 1; c >= 0; c--) later(() => flat(c), still.matches ? 0 : (COLS - 1 - c) * 25);   // packed right to left: 100 ms plus a 120 ms drop
    later(() => { mode = 'kept'; show('kept', { sign: true }); tell('kept');
      later(() => { mode = 'ready'; show('ready'); }, KEPT); }, QUIET); }
  rec.addEventListener('pointerdown', e => { if (e.button) return; if (mode === 'listening') stop(); else { listen(); downAt = Date.now(); } });
  addEventListener('pointerup', () => { if (downAt && mode === 'listening' && Date.now() - downAt > HOLD) stop(); downAt = 0; });
  addEventListener('pointercancel', () => { downAt = 0; });
  rec.addEventListener('click', e => { if (e.detail === 0) mode === 'listening' ? stop() : listen(); });   // keyboard: enter
  new IntersectionObserver(e => { seen = e[0].isIntersecting; }, { threshold: .6 }).observe(play);
  const free = e => !(e.target.closest && e.target.closest('input, textarea, select, button, a, [contenteditable]')) || e.target === rec;
  addEventListener('keydown', e => { if (e.code !== 'Space' || !seen || !free(e)) return; e.preventDefault(); if (e.repeat || held) return;
    held = true; key.classList.add('is-pressed'); rec.classList.add('is-pressed'); if (mode !== 'listening') listen(); });
  addEventListener('keyup', e => { if (e.code !== 'Space' || !held) return; e.preventDefault(); held = false;
    key.classList.remove('is-pressed'); rec.classList.remove('is-pressed'); if (mode === 'listening') stop(); });
})();
