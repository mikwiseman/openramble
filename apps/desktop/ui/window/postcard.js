// The picture that a person takes home: the field as their voice left it, and
// in it whoever they were heard over. It holds no word they said.

import { paintOf } from "../field.js";
import { draw as paintField, plant, step } from "../reeds.js";
import { picture, placeOf } from "./folk.js";

const WIDE = 1080;
const HIGH = 1350;
const MARGIN = 88;
/** The field takes so much of the foot of the picture. */
const FIELD = 620;

const colour = ([red, green, blue]) => `rgb(${red} ${green} ${blue})`;

/** `text` in lines that are no wider than `wide`. */
function wrap(context, text, wide) {
  const lines = [""];
  for (const word of text.split(" ")) {
    const longer = `${lines.at(-1)} ${word}`.trim();
    if (context.measureText(longer).width <= wide || !lines.at(-1)) lines[lines.length - 1] = longer;
    else lines.push(word);
  }
  return lines;
}

async function image(name, colours) {
  const made = new Image();
  made.src = `data:image/svg+xml,${encodeURIComponent(picture(name, colours))}`;
  await made.decode();
  return made;
}

/** A PNG of the result as bytes for `save_picture`: `lines`, `beaten`, `title`, and `words`. */
export async function postcard({ lines = [], beaten = [], title = "", words }) {
  const canvas = document.createElement("canvas");
  Object.assign(canvas, { width: WIDE, height: HIGH });
  const context = canvas.getContext("2d");
  const paint = { ...paintOf(document.body, "--ink"), sun: null };
  const face = getComputedStyle(document.body).fontFamily;
  const [ink, page] = [colour(paint.ink), colour(paint.page)];
  context.fillStyle = page;
  context.fillRect(0, 0, WIDE, HIGH);

  // The words.
  context.fillStyle = ink;
  context.textBaseline = "alphabetic";
  let y = MARGIN + 66;
  context.font = `400 84px ${face}`;
  for (const line of wrap(context, words.head, WIDE - MARGIN * 2)) { context.fillText(line, MARGIN, y); y += 100; }
  context.font = `400 38px ${face}`;
  context.globalAlpha = 0.62;
  for (const line of [title, words.text].filter(Boolean)) { context.fillText(line, MARGIN, y); y += 56; }
  context.globalAlpha = 1;

  // The pages, each as tall as the voice stood over the noise or as many words came through.
  const from = y + 118;
  Object.assign(context, { strokeStyle: ink, lineWidth: 8, lineCap: "round" });
  lines.forEach((line, turn) => {
    const x = MARGIN + 6 + turn * 40;
    const height = Math.max(0, Math.min(1, line.height ?? 0));
    const tall = 26 + height * 74;
    context.globalAlpha = line.verdict === "lost" ? 0.3 : 1;
    context.beginPath();
    context.moveTo(x, from);
    if (line.verdict === "lost") context.lineTo(x + 20, from);
    else context.quadraticCurveTo(x, from - tall * 0.6, x + 17, from - tall);
    context.stroke();
  });
  context.globalAlpha = 1;

  // The field, in the wind of this voice, and who stands in it.
  const field = plant({ width: WIDE / 1.5, height: FIELD / 1.5, size: "stage", seed: 11 });
  const wind = lines.length ? lines.reduce((sum, line) => sum + Math.max(0, Math.min(1, line.height ?? 0)), 0) / lines.length : 0.2;
  for (let time = 0; time < 2.4; time += 1 / 30) step(field, 1 / 30, Math.max(0.15, wind), "listening");
  // The large one stands behind the small ones, as in the field.
  const guests = await Promise.all([...beaten].sort((one, two) => (two === "goose") - (one === "goose")).map(async (name) => {
    const { at, box, high } = placeOf(name);
    const height = Math.min(1, high) * field.height * (at === 0.5 ? 0.9 : 0.8);
    return { drawing: await image(name, { ink, page }), x: at * field.width, height, width: height * box[0] / box[1] };
  }));
  for (const reed of field.reeds) {
    for (const guest of guests) reed.length *= 1 - (reed.depth === 2 ? 0.76 : 0.6) * Math.exp(-(((reed.x - guest.x) / (guest.width * 0.46)) ** 6));
  }
  // The far reeds, the guests, and the near reeds, one over the other.
  const layer = (reeds) => {
    const part = document.createElement("canvas");
    Object.assign(part, { width: WIDE, height: FIELD });
    const on = part.getContext("2d");
    on.scale(1.5, 1.5);
    paintField(on, { ...field, reeds }, paint);
    context.drawImage(part, 0, HIGH - FIELD);
  };
  layer(field.reeds.filter((reed) => reed.depth < 2));
  for (const { drawing, x, height, width } of guests) context.drawImage(drawing, (x - width / 2) * 1.5, HIGH - height * 1.5, width * 1.5, height * 1.5);
  layer(field.reeds.filter((reed) => reed.depth === 2));

  // Whose field it is.
  context.font = `500 34px ${face}`;
  context.textAlign = "right";
  const signed = `${words.game} · ramble.is`;
  context.fillText(signed, WIDE - MARGIN, from);
  const blob = await new Promise((done) => canvas.toBlob(done, "image/png"));
  return blob ? blob.arrayBuffer() : new ArrayBuffer(0);
}
