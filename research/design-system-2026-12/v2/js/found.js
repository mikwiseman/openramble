// Foundations and controls: the specimens are live. page.js already flips switches and chooses segments.
(function () {
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  const restart = (el, cls) => { el.classList.remove(cls); void el.offsetWidth; el.classList.add(cls); };

  // the switcher: the chosen segment is a page block that slides to the one you press
  const place = seg => { const b = seg.querySelector('button[aria-pressed="true"]'); if (!b) return;
    seg.style.setProperty('--sx', b.offsetLeft + 'px'); seg.style.setProperty('--sw', b.offsetWidth + 'px'); seg.classList.add('is-live'); };
  const segs = () => document.querySelectorAll('.seg');
  const placeAll = () => segs().forEach(place);
  (document.fonts ? document.fonts.ready : Promise.resolve()).then(placeAll); addEventListener('resize', placeAll);

  document.addEventListener('click', e => {
    const s = e.target.closest('.seg button'); if (s) place(s.parentNode);
    // record and stop: a press turns one into the other
    const r = e.target.closest('.rec[data-live]');
    if (r) { const on = r.classList.toggle('is-on'); r.setAttribute('aria-label', on ? 'stop' : 'record'); }
    // needs you: pressing the red block is the same as pressing the fix above it
    const f = e.target.closest('[data-fix] .rec');
    if (f) { const b = f.parentNode.querySelector('.btn'); b.classList.add('is-pressed'); setTimeout(() => b.classList.remove('is-pressed'), 160); }
    // copy: the green done sign stands in the block for a second
    const c = e.target.closest('.ibtn[data-copy]');
    if (c && !c.classList.contains('is-done')) { c.classList.add('is-done'); c.setAttribute('aria-label', 'copied'); setTimeout(() => { c.classList.remove('is-done'); c.setAttribute('aria-label', 'copy'); }, 1000); }
    // a button that starts work: soft, with the three blue dots, until the work is done
    const w = e.target.closest('.btn[data-work]');
    if (w && !w.classList.contains('is-busy')) { w.classList.add('is-busy'); setTimeout(() => w.classList.remove('is-busy'), 1800); }
  });

  // the key cap follows the real right command key
  const keys = () => document.querySelectorAll('.key[data-live]');
  addEventListener('keydown', e => { if (e.code === 'MetaRight') keys().forEach(k => k.classList.add('is-pressed')); });
  addEventListener('keyup', e => { if (e.code === 'MetaRight') keys().forEach(k => k.classList.remove('is-pressed')); });
  addEventListener('blur', () => keys().forEach(k => k.classList.remove('is-pressed')));

  // ---------- the skyline ----------
  // a block that appears stays at least 180 ms, and one that leaves stays away 180 ms, so no block changes more than
  // 2.8 times a second. a column only grows or shrinks at its top, so it is always solid. with Reduce Motion it steps four times a second.
  const COLS = 5, ROWS = 5, HOLD = 180;
  const cellsOf = sky => { if (!sky.children.length) for (let c = 0; c < COLS; c++) { const u = document.createElement('u'); for (let r = 0; r < ROWS; r++) u.appendChild(document.createElement('i')); sky.appendChild(u); }
    return [...sky.children].map(u => [...u.children]); };
  const halt = sky => { clearInterval(sky._t); (sky._after || []).forEach(clearTimeout); sky._after = []; };
  const later = (sky, ms, f) => sky._after.push(setTimeout(f, ms));
  const rest = sky => { halt(sky); sky.classList.remove('is-grey', 'is-gone'); cellsOf(sky).forEach(col => col.forEach((b, r) => b.classList.toggle('on', r === 0))); };
  // speak for `ms`, with a short breath in the middle, then call `then`
  function speak(sky, ms, then) {
    rest(sky); const cells = cellsOf(sky);
    const since = cells.map(col => col.map(() => -1e9)), lv = cells.map(() => 1);
    const t0 = performance.now(); let seed = 7;
    const rand = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
    const go = (c, want, now) => {
      while (lv[c] < want && now - since[c][lv[c]] >= HOLD) { cells[c][lv[c]].classList.add('on'); since[c][lv[c]] = now; lv[c]++; }
      while (lv[c] > want && now - since[c][lv[c] - 1] >= HOLD) { lv[c]--; cells[c][lv[c]].classList.remove('on'); since[c][lv[c]] = now; }
    };
    sky._t = setInterval(() => {
      const now = performance.now(), t = now - t0;
      if (t > ms) { clearInterval(sky._t); then && then(cells); return; }
      const breath = t > ms * .42 && t < ms * .56;
      for (let c = 0; c < COLS; c++) go(c, breath ? 1 : 1 + Math.round(rand() * (ROWS - 1) * (.35 + .65 * Math.sin((c + 1) / (COLS + 1) * Math.PI))), now);
    }, still.matches ? 250 : 40);
  }
  // silence while listening: the columns settle to one flat row, right to left, 25 ms apart
  const settle = (sky, cells) => cells.forEach((col, c) => later(sky, still.matches ? 0 : (COLS - 1 - c) * 25, () => col.forEach((b, r) => r && b.classList.remove('on'))));
  // after you let go: no colour at once, the columns drop right to left 20 ms apart (each in 100 ms), the row goes by 300 ms
  function packAway(sky, cells) {
    sky.classList.add('is-grey');
    cells.forEach((col, c) => later(sky, still.matches ? 0 : (COLS - 1 - c) * 20, () => col.forEach((b, r) => r && b.classList.remove('on'))));
    later(sky, still.matches ? 0 : 240, () => sky.classList.add('is-gone'));
  }

  // ---------- motion demos: each plays once when it comes into view, and again on its button ----------
  const demos = {
    press(stage) {   // 90 ms down, a short hold, then back on the spring
      const els = stage.querySelectorAll('.btn, .rec');
      els.forEach(el => el.classList.add('is-pressed'));
      setTimeout(() => els.forEach(el => el.classList.remove('is-pressed')), 320);
    },
    morph(stage) {   // record turns into stop in 220 ms, and back
      const r = stage.querySelector('.rec'); r.classList.remove('is-on');
      setTimeout(() => r.classList.add('is-on'), 120);
      setTimeout(() => r.classList.remove('is-on'), 1500);
    },
    caps(stage) {    // the capsule leaves in 200 ms, and arrives again in 150
      const k = stage.querySelector('.mo-caps'); k.classList.remove('is-in');
      setTimeout(() => k.classList.add('is-in'), 700);
    },
    after(stage) {   // speak, let go, 500 ms with no colour, then writing
      const sky = stage.querySelector('.mo-sky'), wr = stage.querySelector('.mo-wr'); wr.hidden = true;
      speak(sky, 1600, cells => { packAway(sky, cells); later(sky, 500, () => { wr.hidden = false; restart(wr.querySelector('.dots3'), 'is-live'); }); });
    },
    done(stage) { stage.querySelectorAll('.sg.done').forEach(d => restart(d, 'is-new')); }
  };
  const run = row => { const d = demos[row.dataset.demo]; if (d) d(row.querySelector('.mo-stage')); };
  const seen = (el, f, threshold = .5) => { if (!('IntersectionObserver' in window)) return f(true);
    new IntersectionObserver(es => f(es[0].isIntersecting), { threshold }).observe(el); };
  document.querySelectorAll('.mo-row[data-demo]').forEach(row => {
    row.querySelector('.again')?.addEventListener('click', () => run(row));
    let once = false; seen(row, v => { if (v && !once) { once = true; run(row); } });
  });
  // the listening loop runs while it is in view: a phrase, then silence, then the next phrase
  document.querySelectorAll('.mo-row[data-loop="sky"]').forEach(row => {
    const sky = row.querySelector('.mo-sky'); let on = false;
    const phrase = () => { if (!on) return; speak(sky, 2600, cells => { settle(sky, cells); later(sky, 1100, phrase); }); };
    seen(row, v => { if (v && !on) { on = true; phrase(); } else if (!v && on) { on = false; rest(sky); } }, .2);
  });
  // every skyline starts drawn as one flat row, so it never looks empty before it plays
  document.querySelectorAll('.mo-sky').forEach(sky => { if (!sky.children.length) rest(sky); });
})();
