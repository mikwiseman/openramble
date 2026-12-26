// A field to sign in. The signature is kept as lines, not as a picture: it is
// as sharp on paper as it was on the screen.

/** So wide and so high is the field that the lines are written in. */
export const [WIDE, HIGH] = [600, 200];

export function signature(svg, changed) {
  const lines = [];
  let line = null;
  const path = svg.querySelector("path");
  const draw = () => path.setAttribute("d", text());
  const text = () => lines.map((points) => `M${points.map(([x, y]) => `${x} ${y}`).join("L")}${points.length === 1 ? "h.1" : ""}`).join("");

  function place(event) {
    const { left, top, width, height } = svg.getBoundingClientRect();
    return [Math.round(((event.clientX - left) / width) * WIDE), Math.round(((event.clientY - top) / height) * HIGH)];
  }
  svg.addEventListener("pointerdown", (event) => {
    if (event.button) return;
    event.preventDefault();
    svg.setPointerCapture(event.pointerId);
    line = [place(event)];
    lines.push(line);
    draw();
  });
  svg.addEventListener("pointermove", (event) => {
    if (!line) return;
    const between = event.getCoalescedEvents?.() ?? [];
    for (const one of between.length ? between : [event]) line.push(place(one));
    draw();
  });
  for (const name of ["pointerup", "pointercancel"]) svg.addEventListener(name, () => { line = null; changed?.(); });

  return {
    text,
    /** A dot or a slip of the finger is no signature. */
    isThere() {
      let long = 0;
      for (const points of lines) for (let at = 1; at < points.length; at += 1) long += Math.hypot(points[at][0] - points[at - 1][0], points[at][1] - points[at - 1][1]);
      return long > 80;
    },
    clear() { lines.length = 0; draw(); changed?.(); },
  };
}
