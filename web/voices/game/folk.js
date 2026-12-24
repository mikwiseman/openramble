// The ones who make noise, and the small face that shows what to do. Drawn as
// lines from one hand with the signs of the app: ink on paper, round ends, two
// dots for eyes. They have no motion of their own: `move` puts them where the
// sound is that they make at this moment.

const LINE = 'fill="none" stroke-linecap="round" stroke-linejoin="round"';

/** A turn, a size and a place for a part of a drawing, seen from the point `x`, `y`. */
const about = (x, y, { turn = 0, wide = 1, high = wide, right = 0, down = 0 }) =>
  `translate(${(x + right).toFixed(2)} ${(y + down).toFixed(2)}) rotate(${turn.toFixed(2)}) scale(${wide.toFixed(3)} ${high.toFixed(3)}) translate(${-x} ${-y})`;

/** Eyes at `places`: open they are dots, closed they are short lines that hang through. */
const eyes = (places, ink, size = 4.5) => `
  <g data-part="open" fill="${ink}">${places.map(([x, y]) => `<circle cx="${x}" cy="${y}" r="${size}"/>`).join("")}</g>
  <g data-part="shut" stroke="${ink}" ${LINE}>${places.map(([x, y]) => `<path d="M${x - 7} ${y}q7 6 14 0"/>`).join("")}</g>`;

/**
 * Every drawing: its box, where it stands in the field (0...1 across), how
 * high it is against the field, its lines in `ink` on `page`, and how its
 * parts move with a loudness of 0...1 at a time in seconds.
 */
const DRAWINGS = {
  radio: {
    box: [200, 200], at: 0.13, high: 0.44,
    lines: (ink, page) => `
      <g data-part="antenna" stroke="${ink}" ${LINE}><path d="M140 74 172 20"/><circle cx="173" cy="18" r="5" fill="${page}"/></g>
      <path d="M62 74c0-26 76-26 76 0" stroke="${ink}" ${LINE}/>
      <path d="M58 184v14M142 184v14" stroke="${ink}" ${LINE}/>
      <rect x="24" y="74" width="152" height="112" rx="24" fill="${page}" stroke="${ink}"/>
      ${eyes([[56, 104], [144, 104]], ink)}
      <circle cx="100" cy="136" r="33" fill="none" stroke="${ink}"/>
      <g data-part="mouth"><circle cx="100" cy="136" r="15" fill="${ink}"/></g>
      <path d="M46 150h10M46 162h10M144 150h10M144 162h10" stroke="${ink}" ${LINE}/>`,
    move: (part, loud, time) => {
      part("mouth", about(100, 136, { wide: 0.45 + loud * 1.15 }));
      part("antenna", about(140, 74, { turn: Math.sin(time * 21) * 7 * loud }));
    },
  },
  cafe: {
    box: [200, 200], at: 0.31, high: 0.38,
    lines: (ink, page) => `
      <g data-part="steam" stroke="${ink}" ${LINE}><path d="M70 72c-9-12 9-18 0-32M94 66c-9-12 9-20 0-36M118 72c-9-12 9-18 0-32"/></g>
      <g data-part="spoon" stroke="${ink}" ${LINE}><path d="M126 96 158 38"/><ellipse cx="163" cy="28" rx="8" ry="13" transform="rotate(29 163 28)" fill="${page}"/></g>
      <path d="M144 108c36-6 34 46-10 44" stroke="${ink}" ${LINE}/>
      <path d="M42 92h108c0 58-16 86-54 86S42 150 42 92Z" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
      ${eyes([[76, 122], [116, 122]], ink)}
      <g data-part="mouth"><ellipse cx="96" cy="146" rx="10" ry="9" fill="${ink}"/></g>
      <path d="M24 184q72 20 144 0" stroke="${ink}" ${LINE}/>`,
    move: (part, loud, time) => {
      part("mouth", about(96, 146, { wide: 0.7 + loud * 0.3, high: 0.18 + loud * 1.1 }));
      part("spoon", about(126, 96, { turn: Math.sin(time * 26) * 9 * loud }));
      part("steam", about(94, 72, { high: 0.72 + loud * 0.4, right: Math.sin(time * 3) * 3 * loud }));
    },
  },
  neighbours: {
    box: [260, 200], at: 0.7, high: 0.46,
    lines: (ink, page) => `
      <g data-part="left">
        <path d="M6 200c0-46 24-58 52-58s50 14 50 58" fill="${page}" stroke="${ink}"/>
        <circle cx="66" cy="44" r="15" fill="${page}" stroke="${ink}"/>
        <circle cx="62" cy="98" r="44" fill="${page}" stroke="${ink}"/>
        <path d="M22 80c20 2 36-6 42-24 8 14 22 20 40 20" stroke="${ink}" ${LINE}/>
        ${eyes([[70, 94], [94, 94]], ink)}
        <g data-part="mouth"><ellipse cx="84" cy="119" rx="13" ry="12" fill="${ink}"/></g>
      </g>
      <g data-part="right">
        <path d="M152 200c0-44 24-58 50-58s52 12 52 58" fill="${page}" stroke="${ink}"/>
        <circle cx="198" cy="98" r="44" fill="${page}" stroke="${ink}"/>
        <path d="M156 84c-16 0-24 4-26 8 14 4 30 2 40-2 26-8 50-8 70 0-2-26-20-42-44-42-22 0-36 14-40 36Z" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
        ${eyes([[166, 104], [190, 104]], ink)}
        <g data-part="other"><ellipse cx="176" cy="126" rx="13" ry="11" fill="${ink}"/></g>
      </g>
      <g data-part="words" stroke="${ink}" ${LINE}><path d="M118 34v-18M134 38l10-16M128 58h.1"/></g>`,
    move: (part, loud, time) => {
      // One of them talks, then the other: nobody listens anyway.
      const turn = Math.sin(time * 1.9) > 0 ? 1 : 0;
      part("mouth", about(84, 119, { wide: 0.8, high: 0.16 + (turn ? loud * 1.15 : 0) }));
      part("other", about(176, 126, { wide: 0.8, high: 0.16 + (turn ? 0 : loud * 1.15) }));
      part("left", about(58, 200, { turn: turn ? 5 * loud : -1.5 * loud }));
      part("right", about(202, 200, { turn: turn ? 1.5 * loud : -5 * loud }));
      part("words", about(128, 40, { wide: Math.min(1, loud * 1.6) }));
    },
  },
  band: {
    box: [220, 220], at: 0.885, high: 0.54,
    lines: (ink, page) => `
      <g data-part="notes" stroke="${ink}" ${LINE}><path d="M182 40V14l20-5v26"/><circle cx="176" cy="41" r="6" fill="${ink}"/><circle cx="196" cy="36" r="6" fill="${ink}"/></g>
      <path d="M4 220c0-44 20-56 46-56s46 12 46 56" fill="${page}" stroke="${ink}"/>
      <circle cx="52" cy="120" r="42" fill="${page}" stroke="${ink}"/>
      <path d="M14 98c-2-40 20-52 40-52s40 14 38 50c-24-10-52-10-78 2Z" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
      <path d="M52 46c-6-12 0-24 12-26 6 10 2 22-12 26Z" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
      ${eyes([[54, 114], [78, 114]], ink)}
      <g data-part="cheek"><circle cx="58" cy="138" r="13" fill="${page}" stroke="${ink}"/></g>
      <path d="M78 140h22" stroke="${ink}" stroke-width="9" ${LINE}/>
      <g data-part="tuba">
        <path d="M128 128c-44 0-44 74 6 74s50-74 6-74" fill="${page}" stroke="${ink}"/>
        <path d="M116 164c0 18 36 18 36 0V98c0-26 12-38 26-50H90c14 12 26 24 26 50Z" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
        <ellipse data-part="bell" cx="134" cy="48" rx="45" ry="10" fill="${page}" stroke="${ink}"/>
        <path d="M124 112h20M124 124h20M124 136h20" stroke="${ink}" ${LINE}/>
      </g>`,
    move: (part, loud, time) => {
      part("cheek", about(62, 138, { wide: 0.55 + loud * 0.85 }));
      part("tuba", about(134, 200, { wide: 1 + loud * 0.05, turn: Math.sin(time * 9) * 3 * loud }));
      part("bell", about(134, 48, { wide: 1 + loud * 0.12, high: 1 + loud * 0.5 }));
      part("notes", about(188, 40, { wide: Math.min(1, loud * 1.5), turn: Math.sin(time * 5) * 12, down: -loud * 8 }));
    },
  },
  goose: {
    box: [240, 320], at: 0.5, high: 0.86,
    lines: (ink, page) => `
      <path d="M18 322c-6-22-2-34-12-52 22 6 32-2 44-14 24-24 58-24 64-62 6-36-26-62-22-108 2-32 22-50 46-50s42 18 42 42c0 14-8 24-8 40 0 32 30 48 34 96 4 40-6 76-14 108" fill="${page}" stroke="${ink}" stroke-linejoin="round"/>
      <path d="M62 300c10-44 62-54 96-18-22 0-28 10-26 22-18-6-28 0-32 12" stroke="${ink}" ${LINE}/>
      <g data-part="jaw"><path d="M176 86 214 92c-8 12-24 14-40 8Z" fill="${ink}" stroke="${ink}" stroke-linejoin="round"/></g>
      <g data-part="beak"><path d="M176 64c18 2 36 10 46 22-14 6-32 4-48 0Z" fill="${ink}" stroke="${ink}" stroke-linejoin="round"/></g>
      ${eyes([[148, 70]], ink, 6)}
      <path d="M132 52q12-10 28-3" stroke="${ink}" ${LINE}/>`,
    move: (part, loud) => {
      part("jaw", about(176, 88, { turn: loud * 30 }));
      part("beak", about(176, 80, { turn: loud * -16 }));
    },
  },
  // The small face beside the words: it does what the person should do.
  face: {
    box: [120, 120],
    lines: (ink, page) => `
      <path d="M60 18c-2-8 4-13 12-14" stroke="${ink}" ${LINE}/>
      <circle cx="60" cy="66" r="48" fill="${page}" stroke="${ink}"/>
      ${eyes([[43, 58], [77, 58]], ink, 5)}
      <g data-part="talks"><ellipse cx="60" cy="84" rx="14" ry="13" fill="${ink}"/></g>
      <path data-part="smiles" d="M40 78q20 22 40 0" stroke="${ink}" ${LINE}/>
      <path data-part="sighs" d="M44 88q16-9 32 0" stroke="${ink}" ${LINE}/>
      <g data-part="hushes" stroke="${ink}" ${LINE}><path d="M52 84h16"/><path d="M53 118V80c0-9 14-9 14 0v20h12c8 0 10 6 8 18" fill="${page}"/></g>`,
    move: () => {},
  },
};

export const placeOf = (name) => DRAWINGS[name];

/** The lines of a drawing as a picture of its own, for a canvas. */
export function picture(name, { ink, page, stroke = 4.5 }) {
  const { box: [wide, high], lines } = DRAWINGS[name];
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="-8 -8 ${wide + 16} ${high + 16}" width="${wide * 2}" height="${high * 2}" stroke-width="${stroke}">${lines(ink, page).replace(/<g data-part="(shut|talks|sighs|hushes)"[\s\S]*?<\/g>/g, "")}</svg>`;
}

const SVG = "http://www.w3.org/2000/svg";
/** A drawing on the page. `move(loud, time)` puts its parts where the sound is, `sleep` shuts its eyes. */
export function draw(name) {
  const { box: [wide, high], lines, move } = DRAWINGS[name];
  const node = document.createElementNS(SVG, "svg");
  node.setAttribute("viewBox", `-8 -8 ${wide + 16} ${high + 8}`);
  node.setAttribute("class", `folk is-${name}`);
  node.setAttribute("aria-hidden", "true");
  node.innerHTML = lines("currentColor", "var(--page)");
  const parts = Object.fromEntries([...node.querySelectorAll("[data-part]")].map((part) => [part.dataset.part, part]));
  const put = (part, change) => parts[part].setAttribute("transform", change);
  move(put, 0, 0);
  return {
    node,
    parts,
    move: (loud, time) => move(put, loud, time),
    sleep: (does) => node.classList.toggle("is-asleep", does),
  };
}
