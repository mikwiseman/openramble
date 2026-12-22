// Draws the moving picture on top of the README: the reeds, bent by eleven
// seconds of a real voice, as an SVG that plays by itself.
//
//   node design/motion/hero.mjs
//
// The voice is web/ramble/tests/inaugural.wav, a recording in the public
// domain. The reeds are planted and moved by apps/desktop/ui/reeds.js, so the
// picture shows what the apps draw. Every reed is one curve whose places are
// written down a few times a second; the browser draws what is between them.
// It plays four times and then stands still, so an open page costs nothing.

import { readFileSync, writeFileSync } from "node:fs";
import { plant, pose, step } from "../../apps/desktop/ui/reeds.js";

const here = (path) => new URL(path, import.meta.url);
const tokens = JSON.parse(readFileSync(here("../tokens.json"))).colour;
const words = readFileSync(here("./hero-words.svg"), "utf8").trim();

const WIDTH = 1200;
const HEIGHT = 560;
const TOP = 206; // where the field begins, under the words
const SCALE = 1.62; // the reeds are drawn larger than in a window, so there are fewer
const FRAME = 1 / 60;
const PLACES = [5, 6, 8]; // how often a second the far, the middle and the near row are written down
const SHADES = 4;
const PLAYS = 4;

/** How loud the voice is, once per frame, on the scale of the apps. */
function voice() {
  const file = readFileSync(here("../../web/ramble/tests/inaugural.wav"));
  const from = file.indexOf("data") + 8;
  const count = Math.floor((file.length - from) / 2);
  const size = Math.round(16000 * FRAME);
  const levels = [];
  let level = 0;
  for (let at = 0; at + size <= count; at += size) {
    let power = 0;
    for (let index = at; index < at + size; index += 1) power += (file.readInt16LE(from + index * 2) / 32768) ** 2;
    const now = (10 * Math.log10(power / size + 1e-12) + 50) / 35;
    level = Math.max(Math.min(1, Math.max(0, now)), level * Math.exp(-FRAME / 0.08));
    levels.push(level);
  }
  return levels;
}

const levels = voice();
const SECONDS = Math.round(levels.length * FRAME);
const FRAMES = Math.round(SECONDS / FRAME);
const field = plant({ width: WIDTH / SCALE, height: (HEIGHT - TOP) / SCALE, seed: 7 });

/** Everything the picture needs to know about one moment. */
const moment = () => ({
  level: field.level,
  reeds: field.reeds.map((reed) => {
    const { foot, belly, tip, ink } = pose(field, reed);
    return [belly[0] - foot[0], belly[1] - foot[1], tip[0] - foot[0], tip[1] - foot[1], ink];
  }),
});

// The first time through only wakes the field. The picture is the second time,
// and its last second flows into its first, so that nobody sees where it ends.
const film = [];
const JOIN = Math.round(1.2 / FRAME);
for (let frame = 0; frame < FRAMES * 2 + JOIN; frame += 1) {
  step(field, FRAME, levels[frame % FRAMES] ?? 0);
  if (frame >= FRAMES) film.push(moment());
}
const mix = (one, two, amount) => one + (two - one) * amount;
for (let frame = 0; frame < JOIN; frame += 1) {
  const amount = frame / JOIN;
  const smooth = amount * amount * (3 - 2 * amount);
  const [later, now] = [film[FRAMES + frame], film[frame]];
  film[frame] = {
    level: mix(later.level, now.level, smooth),
    reeds: now.reeds.map((reed, index) => reed.map((value, part) => mix(later.reeds[index][part], value, smooth))),
  };
}

const short = (value, digits = 1) => String(Number(value.toFixed(digits))).replace(/^(-?)0\./, "$1.");
/** Numbers in a row, without the spaces that a minus makes needless. */
const row = (...numbers) => numbers.map((number) => short(number * SCALE)).join(" ").replaceAll(" -", "-");
const times = (perSecond) => Array.from({ length: SECONDS * perSecond + 1 }, (_, index) => Math.round(index / perSecond / FRAME) % FRAMES);
const animate = (name, values) => `<animate attributeName="${name}" dur="${SECONDS}s" repeatCount="${PLAYS}" fill="freeze" values="${values.join(";")}"/>`;

/** A thin line for a far reed; for a near one a blade, wide at the foot. */
function curve(reed, [bellyX, bellyY, tipX, tipY]) {
  if (reed.depth < 2) return `M0 0Q${row(bellyX, bellyY, tipX, tipY)}`;
  const half = reed.width / 2;
  const angle = Math.atan2(tipY, tipX) + Math.PI / 2;
  const [x, y] = [Math.cos(angle) * half, Math.sin(angle) * half];
  return `M${row(half, 0)}Q${row(bellyX + x * 0.8, bellyY + y * 0.8, tipX + x * 0.3, tipY + y * 0.3)}L${row(tipX - x * 0.3, tipY - y * 0.3)}Q${row(bellyX - x * 0.8, bellyY - y * 0.8, -half, 0)}Z`;
}

/** The seed head: a slim drop that ends at the tip. */
function ear(reed, [bellyX, bellyY, tipX, tipY]) {
  const angle = Math.atan2(tipY - bellyY, tipX - bellyX);
  const long = (6 + reed.length * 0.045) * 1.15;
  const [x, y] = [tipX - Math.cos(angle) * long * 0.7, tipY - Math.sin(angle) * long * 0.7];
  const [alongX, alongY] = [Math.cos(angle) * long, Math.sin(angle) * long];
  // A curve reaches half as far as the point that pulls it.
  const [sideX, sideY] = [-Math.sin(angle) * reed.width * 1.9, Math.cos(angle) * reed.width * 1.9];
  return `M${row(x - alongX, y - alongY)}Q${row(x + sideX, y + sideY, x + alongX, y + alongY)}Q${row(x - sideX, y - sideY, x - alongX, y - alongY)}Z`;
}

/** The field ends softly at both sides, sooner on the side the wind blows to. */
const side = (reed) => Math.min(1, Math.max(0, Math.min(reed.x, field.width - reed.x - reed.length * 0.62) / (field.width * 0.09)));

/** The field as SVG: moving, or as it stands in frame `still`. */
function reeds(still) {
  const parts = field.rows.map(() => []);
  field.reeds.forEach((reed, index) => {
    if (side(reed) === 0) return;
    const x = short(reed.x * SCALE);
    const moves = (name, draw, perSecond) => still === undefined
      ? `>${animate(name, times(perSecond).map((frame) => draw(film[frame].reeds[index])))}` : ` ${name}="${draw(film[still].reeds[index])}">`;
    const ink = moves("opacity", (reedNow) => short(reedNow[4] * side(reed), 2), SHADES);
    const shape = moves("d", (reedNow) => curve(reed, reedNow), PLACES[reed.depth]);
    const wide = reed.depth < 2 ? ` stroke-width="${short(reed.width * SCALE)}"` : "";
    const head = reed.ear ? `<path class="ear"${moves("d", (reedNow) => ear(reed, reedNow), PLACES[reed.depth])}</path>` : "";
    parts[reed.depth].push(`<g transform="translate(${x})"${ink}<path${wide}${shape}</path>${head}</g>`);
  });
  return parts.map((part, depth) => `<g class="${depth < 2 ? "line" : "blade"}">${part.join("")}</g>`).join("\n");
}

const loudest = film.slice(0, FRAMES).reduce((best, now, frame) => (now.level > film[best].level ? frame : best), 0);
const radius = Math.min(field.width * 0.8, field.height) * 0.145 * SCALE;
const sunY = (HEIGHT - TOP) * 0.4;
const sunAt = (perSecond, draw) => times(perSecond).map((frame) => short(draw(film[frame].level)));

function picture(look) {
  const ink = tokens.ink[look];
  const soft = tokens.secondary[look];
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${WIDTH} ${HEIGHT}" width="${WIDTH}" height="${HEIGHT}" role="img">
<!-- Made by design/motion/hero.mjs -->
<title>Ramble. Think out loud. Even in a noisy room.</title>
<desc>A field of reeds under a red sun bends with a real voice.</desc>
<style>.ink{fill:${ink}}.soft{fill:${soft}}.line path{fill:none;stroke:url(#reed);stroke-linecap:round}.blade path,.line .ear{fill:url(#reed);stroke:none}.still{display:none}@media(prefers-reduced-motion:reduce){.moving{display:none}.still{display:inline}}</style>
<defs>
<linearGradient id="face" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#ff3b30"/><stop offset="1" stop-color="${tokens.live.light}"/></linearGradient>
<radialGradient id="glow"><stop offset=".3" stop-color="#ff3b30" stop-opacity=".26"/><stop offset="1" stop-color="#ff3b30" stop-opacity="0"/></radialGradient>
<linearGradient id="reed" gradientUnits="userSpaceOnUse" x1="0" y1="${short((TOP - HEIGHT) * 0.28)}" x2="0" y2="0"><stop stop-color="${ink}"/><stop offset="1" stop-color="${ink}" stop-opacity="0"/></linearGradient>
</defs>
<g transform="translate(533 23.5) scale(.0336)"><path class="ink" d="M228 264H352Q388 264 388 300V380C448 259 536 192 620 192Q656 192 656 228V404Q656 440 620 440C470 440 416 517 416 664V796Q416 832 380 832H228Q192 832 192 796V300Q192 264 228 264Z"/><circle cx="808" cy="316" r="96" fill="#ff3b30"/></g>
${words}
<g transform="translate(${WIDTH / 2} ${TOP + sunY})">
<circle r="${short(radius * 2.9)}" fill="url(#glow)">${animate("r", sunAt(8, (level) => radius * (2.3 + level * 1.5)))}</circle>
<circle r="${short(radius)}" fill="url(#face)">${animate("r", sunAt(8, (level) => radius * (1 + level * 0.06)))}</circle>
</g>
<g class="moving" transform="translate(0 ${HEIGHT + 2})">
${reeds()}
</g>
<g class="still" transform="translate(0 ${HEIGHT + 2})">
${reeds(loudest)}
</g>
</svg>
`;
}

for (const [look, name] of [["light", "ramble"], ["dark", "ramble-night"]]) {
  writeFileSync(here(`../../docs/images/${name}.svg`), picture(look));
}
