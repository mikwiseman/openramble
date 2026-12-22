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

  /** Whether what is dictated there may appear here. Only once it wanted to. */
  function writesRow({ id, name, writes }, say) {
    const line = document.createElement("label");
    line.className = "settings-row is-switch devices-writes";
    const text = document.createElement("span");
    text.className = "settings-row-text";
    const title = document.createElement("span");
    title.textContent = say.label("devices.mayWrite");
    const under = document.createElement("span");
    under.className = "t-note";
    under.textContent = say.say("devices.mayWriteNote");
    text.append(title, under);
    const toggle = document.createElement("input");
    toggle.type = "checkbox";
    toggle.className = "tog";
    toggle.checked = writes;
    toggle.setAttribute("aria-label", `${title.textContent}: ${name}`);
    toggle.addEventListener("change", () => ask("let_device_write", { id, allow: toggle.checked }));
    line.append(text, toggle);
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
        ...(adding ? [] : devices).flatMap((device) => {
          const { id, name, met, writes } = device;
          const synced = met ? say.say("devices.synced", { when: say.when(met / 1000) }) : "";
          const known = row(name, synced, say.label("devices.forget"), () => ask("forget_device", { id }));
          return typeof writes === "boolean" ? [known, writesRow(device, say)] : [known];
        }),
      );
      problemLine.hidden = !problem;
      problemLine.querySelector("span").textContent = problem ? say.say(`devices.${problem}`) : "";
    },
  };
}
