// The person's own devices, which keep one dictionary and one set of numbers: a
// row of Settings with everything about them under it. Adding one takes three
// steps in the same place: choose it, compare six digits, done.

import { app, attempt } from "./app.js";
import { announce, note, pill, settingRow } from "./controls.js";
import { make, own, part } from "./dom.js";
import { devicesPlan, spaced } from "./settings-rules.mjs";

export function devicesRow() {
  const add = (adding) => attempt("set_adding_device", { adding });

  function head() {
    const { step } = devicesPlan(app.devices);
    const title = app.say.label("settings.devices");
    const name = app.say.label("devices.add");
    const isLooking = step === "looking";
    const stopLabel = app.say.label("cancel");
    return settingRow({
      title,
      hint: isLooking ? app.say.say("devices.looking", { add: name }) : app.say.say("settings.devicesNote"),
      // While digits are compared there is one question, and nothing beside it.
      control: ["resting", "looking"].includes(step) && pill({
        label: isLooking ? stopLabel : name,
        "aria-label": isLooking ? `${stopLabel}: ${title}` : undefined,
        does: "add-device", act: () => add(!isLooking),
      }),
    });
  }

  /** One device: to add it while one is added, and else to forget it. */
  function device({ id, name, met }, isNear) {
    const label = app.say.label(isNear ? "devices.connect" : "devices.forget");
    return settingRow({
      className: "is-part", title: own(name), hint: !isNear && met ? app.say.say("devices.synced", { when: app.say.when(met / 1000) }) : null,
      control: pill({
        label, kind: isNear ? "ink" : "soft", does: `${isNear ? "connect" : "forget"}-${id}`, "aria-label": `${label}: ${name}`,
        act: () => attempt(isNear ? "add_device" : "forget_device", { id }),
      }),
    });
  }

  const question = ({ name, waits }) => app.say.say(waits ? "devices.waiting" : "devices.compare", { name });
  /** Six digits, the same on both screens, and the one question about them. */
  function comparing(asking) {
    const answer = (same, id, kind) => pill({ label: app.say.label(id), kind, does: same ? "same" : "different", act: () => attempt("compare_device", { same }) });
    return make("div", { className: "digits-asked", role: "group", "aria-label": question(asking) },
      make("p", {}, question(asking)),
      // One digit after another, and not a number of six.
      make("output", { className: "digits", dir: "ltr", "aria-label": [...asking.digits].join(" ") }, spaced(asking.digits)),
      !asking.waits && make("div", { className: "digits-foot" }, answer(true, "devices.same", "ink"), answer(false, "devices.different", "soft")));
  }

  const drawn = part(make("div", { className: "setting-block", dataset: { setting: "devices" }, tabIndex: -1 }));
  let said = null;
  let saidProblem = null;
  function paint() {
    const { asking, problem } = app.devices;
    const { step, rows } = devicesPlan(app.devices);
    const hadFocus = drawn.host.contains(document.activeElement);
    drawn.draw([app.devices], () => [
      head(),
      problem && note(app.say.say(`devices.${problem}`)),
      asking && comparing(asking),
      ...rows.map((one) => device(one, step === "looking")),
    ]);
    if (hadFocus && !drawn.host.contains(document.activeElement)) {
      (drawn.host.querySelector(".digits-foot button:not(:disabled)") ?? drawn.host.querySelector('[data-does="add-device"]') ?? drawn.host.querySelector("button:not(:disabled)") ?? drawn.host)?.focus({ preventScroll: true });
    }
    // The question comes from another device, while the keyboard is elsewhere.
    const now = asking && question(asking);
    if (now && now !== said) announce(now);
    said = now;
    if (problem && problem !== saidProblem) announce(app.say.say(`devices.${problem}`));
    saidProblem = problem ?? null;
  }
  return {
    node: drawn.host,
    paint,
    /** This computer says its name to others only while the row is here. */
    close() {
      if (app.devices.adding) add(false);
    },
  };
}
