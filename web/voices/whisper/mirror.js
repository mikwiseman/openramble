// The person's own picture in a circle. Nobody should forget that a camera is
// on, and everybody sees by themselves whether their mouth is in it. The rim
// grows with the whisper, and is red while something is recorded.

import { el } from "../dom.js";
import { look } from "../shell.js";

/** So many milliseconds between two pictures. */
const EVERY = 90;
const SIZE = 264;

/** `level()` says how loud it is now, 0...1, and `sees(isFaceThere)` hears about each picture. */
export function mirror({ words, level, sees }) {
  const canvas = el("canvas", { width: SIZE, height: SIZE, role: "img", "aria-label": words });
  const node = el("div", { class: "mirror" }, canvas);
  const paper = canvas.getContext("2d");
  let turn = 0; // odd while the camera is on: a loop from before stops by it

  async function draw(mine) {
    const { picture, isFaceThere } = await look();
    if (mine !== turn || !picture) return;
    const image = await createImageBitmap(picture);
    const side = Math.min(image.width, image.height);
    // Turned round, as in a mirror. The film itself isn't.
    paper.setTransform(-1, 0, 0, 1, SIZE, 0);
    paper.drawImage(image, (image.width - side) / 2, (image.height - side) / 2, side, side, 0, 0, SIZE, SIZE);
    image.close();
    sees(isFaceThere);
  }
  function rim(mine) {
    if (mine !== turn) return;
    node.style.setProperty("--loud", level().toFixed(3));
    requestAnimationFrame(() => rim(mine));
  }
  return {
    node,
    records: (is) => node.classList.toggle("is-recorded", is),
    async live(on) {
      if (on === Boolean(turn % 2)) return;
      const mine = turn += 1;
      if (!on) { paper.clearRect(0, 0, SIZE, SIZE); return; }
      rim(mine);
      // A picture that doesn't come is no reason to stop: the film says how many it has.
      while (mine === turn) await Promise.all([draw(mine).catch(() => {}), new Promise((go) => setTimeout(go, EVERY))]);
    },
  };
}
