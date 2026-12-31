// Whether a take was whispered or spoken. A voice has a pitch, a whisper has
// none: that is all this looks for. Pure numbers in, one number out; it doesn't
// know which words were said.

/** Everything is looked at with so many samples a second. */
const RATE = 16_000;
/** One look: 40 ms, every 20 ms. */
const [LOOK, STEP] = [640, 320];
/** A pitch between 80 and 350 Hz comes back after so many samples. */
const [SHORTEST, LONGEST] = [46, 200];
/** From this likeness to itself on a look has a pitch. */
const ALIKE = 0.6;

/** One filter of the second order, `kind` "high" or "low" for what goes through. */
function filter(samples, rate, kind, edge, q) {
  const turn = (2 * Math.PI * edge) / rate;
  const [cos, alpha] = [Math.cos(turn), Math.sin(turn) / (2 * q)];
  const side = kind === "high" ? (1 + cos) / 2 : (1 - cos) / 2;
  const middle = kind === "high" ? -(1 + cos) : 1 - cos;
  const [b0, b1, a1, a2] = [side / (1 + alpha), middle / (1 + alpha), (-2 * cos) / (1 + alpha), (1 - alpha) / (1 + alpha)];
  const made = new Float32Array(samples.length);
  let [x1, x2, y1, y2] = [0, 0, 0, 0];
  for (let at = 0; at < samples.length; at += 1) {
    const x = samples[at];
    const y = b0 * (x + x2) + b1 * x1 - a1 * y1 - a2 * y2;
    made[at] = y;
    [x2, x1, y2, y1] = [x1, x, y1, y];
  }
  return made;
}

/** Without the rumble of a desk and the hiss above speech, 16,000 samples a second. */
function prepared(samples, rate) {
  let clean = samples;
  for (const [kind, edge] of [["high", 90], ["low", 3_500]]) for (const q of [0.541, 1.307]) clean = filter(clean, rate, kind, edge, q);
  const made = new Float32Array(Math.floor((clean.length * RATE) / rate));
  for (let at = 0; at < made.length; at += 1) {
    const place = (at * rate) / RATE;
    const from = Math.floor(place);
    made[at] = clean[from] + (place - from) * ((clean[from + 1] ?? clean[from]) - clean[from]);
  }
  return made;
}

const WINDOW = Float32Array.from({ length: LOOK }, (_, at) => 0.5 - 0.5 * Math.cos((2 * Math.PI * at) / (LOOK - 1)));
/** The sum of `samples` times itself `later`. */
function echo(samples, later) {
  let sum = 0;
  for (let at = later; at < LOOK; at += 1) sum += samples[at] * samples[at - later];
  return sum;
}
const OF_WINDOW = Float32Array.from({ length: LONGEST }, (_, later) => echo(WINDOW, later) / echo(WINDOW, 0));

/**
 * What a take holds: `pitched`, the share of its loud part that has a pitch
 * (0...1, or null when nothing stands out of the room), and `above`, how many dB
 * the loud part stands over the quiet one.
 */
export function listenFor(samples, rate) {
  const sound = prepared(samples, rate);
  const looks = [];
  for (let from = 0; from + LOOK <= sound.length; from += STEP) {
    const part = sound.subarray(from, from + LOOK).map((sample, at) => sample * WINDOW[at]);
    looks.push({ part, loud: 10 * Math.log10(echo(part, 0) / LOOK + 1e-10) });
  }
  if (looks.length < 10) return { pitched: null, above: 0 };
  const sorted = looks.map(({ loud }) => loud).sort((one, two) => one - two);
  const [room, voice] = [0.1, 0.95].map((part) => sorted[Math.floor(part * (sorted.length - 1))]);
  const line = room + Math.max(6, (voice - room) * 0.35);
  const said = looks.filter(({ loud }) => loud > line);
  if (!said.length) return { pitched: null, above: voice - room };
  const hasPitch = ({ part }) => {
    const whole = echo(part, 0);
    for (let later = SHORTEST; later < LONGEST; later += 1) if (echo(part, later) / whole / OF_WINDOW[later] > ALIKE) return true;
    return false;
  };
  return { pitched: said.filter(hasPitch).length / said.length, above: voice - room };
}

/** A take is a voice from here on. Between the two lies the husky one, which may stay. */
export const VOICE = 0.5;
/** Less than so many dB over the room and nobody said anything that could be heard. */
export const NOTHING = 4;

/** "voice" for a take that was spoken, "nothing" for an empty one, null for a whisper. */
export function wrong({ pitched, above }) {
  if (pitched === null || above < NOTHING) return "nothing";
  return pitched >= VOICE ? "voice" : null;
}
