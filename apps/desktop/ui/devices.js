// The person's own devices, which keep one dictionary and one set of numbers.
// Adding one takes three steps in this card: choose it, compare six digits, done.

/** `482913` as `482 913`, the way both screens show it. */
export const spaced = (digits) => digits.replace(/(\d{3})(?=\d)/g, "$1 ");

/** The card `root`. `ask(command, values)` speaks to the app. */
export function devicesCard(root, problemLine, ask) {
  const part = (name) => root.querySelector(`#devices-${name}`);
  const add = root.querySelector("#add-device");
  let view = { devices: [], adding: false, nearby: [], asking: null, problem: null };

  function row(name, note, label, act) {
    const line = document.createElement("div");
    line.className = "settings-row";
    const text = document.createElement("span");
    text.className = "settings-row-text";
    // A name reads in its own direction.
    const title = document.createElement("bdi");
    title.className = "t-label";
    title.textContent = name;
    text.append(title);
    if (note) {
      const under = document.createElement("span");
      under.className = "t-note";
      under.textContent = note;
      text.append(under);
    }
    const button = document.createElement("button");
    button.type = "button";
    button.className = "btn content";
    button.textContent = label;
    button.setAttribute("aria-label", `${label}: ${name}`);
    button.addEventListener("click", act);
    line.append(text, button);
    return line;
  }

  add.addEventListener("click", () => ask("set_adding_device", { adding: !view.adding }));
  part("same").addEventListener("click", () => ask("compare_device", { same: true }));
  part("different").addEventListener("click", () => ask("compare_device", { same: false }));

  return {
    get isAdding() {
      return view.adding;
    },
    paint(next, say) {
      view = next;
      const { devices, adding, nearby, asking, problem } = view;
      const button = say.label("devices.add");
      part("note").textContent = adding && !asking ? say.say("devices.looking", { add: button }) : say.say("devices.note");
      add.textContent = adding ? say.label("cancel") : button;
      add.hidden = Boolean(asking);

      part("compare").hidden = !asking;
      if (asking) {
        const { name, digits, waits } = asking;
        part("question").textContent = say.say(waits ? "devices.waiting" : "devices.compare", { name });
        part("digits").textContent = spaced(digits);
        part("answers").hidden = waits;
      }

      const near = adding && !asking ? nearby : [];
      part("list").replaceChildren(
        ...near.map(({ id, name }) => row(name, "", say.label("devices.connect"), () => ask("add_device", { id }))),
        ...(adding ? [] : devices).map(({ id, name, met }) =>
          row(name, met ? say.say("devices.synced", { when: say.when(met / 1000) }) : "", say.label("devices.forget"), () =>
            ask("forget_device", { id }),
          ),
        ),
      );
      problemLine.hidden = !problem;
      problemLine.querySelector("span").textContent = problem ? say.say(problem, { add: button }) : "";
    },
  };
}
