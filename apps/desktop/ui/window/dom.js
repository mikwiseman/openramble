// How the window makes its elements. No words here, and no colours.

/**
 * An element with its properties: `make("button", { className: "pill", onclick }, "Copy")`.
 * What the element has no property for becomes an attribute, `dataset` its data.
 * Nothing (null, undefined, false) among the properties or the children is left out.
 */
export function make(name, props = {}, ...inside) {
  const element = document.createElement(name);
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined || value === null) continue;
    if (key === "dataset") {
      for (const [one, what] of Object.entries(value)) if (what !== undefined && what !== null) element.dataset[one] = what;
    } else if (key.includes("-") || key === "role") element.setAttribute(key, value);
    else if (key in element) element[key] = value;
    else if (value !== false) element.setAttribute(key, value === true ? "" : value);
  }
  element.append(...inside.flat().filter((one) => one !== undefined && one !== null && one !== false));
  return element;
}

/** One of the signs in ui/icons, in the colour of the words round it. `ic-` is a filled one, `il-` a drawn one. */
export const sign = (name, size) => make("span", { className: `ic ${name}${size ? ` is-${size}` : ""}`, "aria-hidden": "true" });

export const show = (node, isVisible) => node.toggleAttribute("hidden", !isVisible);
/** Words that stand there already are not written again: that would be drawn. */
export const write = (node, text) => {
  if (node.textContent !== text) node.textContent = text;
};
export const attribute = (node, name, value) => {
  if (value === null) node.removeAttribute(name);
  else if (node.getAttribute(name) !== String(value)) node.setAttribute(name, value);
};

/** Draws `host` again with `draw`, and gives the keyboard back to the control with the same `data-does`. */
export function redraw(host, draw) {
  const focused = host.contains(document.activeElement) && host !== document.activeElement ? document.activeElement : null;
  // While a menu has focus, its button can change too (a microphone was plugged in).
  const expanded = host.querySelector('[aria-haspopup="menu"][aria-expanded="true"]');
  const before = expanded ?? focused;
  const does = before?.dataset.does;
  draw();
  if (!does || before.isConnected) return;
  const next = host.querySelector(`[data-does="${CSS.escape(does)}"]`);
  if (!expanded) return next?.focus({ preventScroll: true });
  // A menu whose button has none any more keeps the keyboard until it is left.
  if (next?.getAttribute("aria-haspopup") !== "menu") return;
  const stood = document.activeElement.closest(".menu-item")?.textContent;
  next.click();
  // The arrows go on from the same choice, wherever it stands now.
  [...document.querySelectorAll(".menu-item:not(:disabled)")].find((one) => one.textContent === stood)?.focus();
}

/**
 * A part of a page that is drawn again only for something new: `part.draw(from, make)`
 * calls `make()` for its children when one of the values in `from` is another than last time.
 */
export function part(host) {
  let last = null;
  return {
    host,
    draw(from, children) {
      if (last && from.length === last.length && from.every((one, at) => Object.is(one, last[at]))) return false;
      last = from;
      redraw(host, () => host.replaceChildren(...[children()].flat().filter((one) => one !== undefined && one !== null && one !== false)));
      return true;
    },
  };
}

/** `work`, one at a time: whoever asks while it is done has it done once more after that, and waits for it. */
export function inTurn(work) {
  let going = null;
  let isAsked = false;
  async function run() {
    try {
      while (isAsked) {
        isAsked = false;
        await work();
      }
    } finally {
      going = null;
    }
  }
  return () => {
    isAsked = true;
    return (going ??= run());
  };
}

/** A person's own words and names: they read in their own direction, whatever is round them. */
export const own = (text, name = "bdi", className) => make(name, { className, dir: "auto" }, text);

/** A field reads the way of what is in it, or, while it is empty, of the example it shows. */
export function direct(field) {
  field.dir = field.value ? "auto" : /^[^\p{L}]*\p{Script=Hebrew}/u.test(field.placeholder) ? "rtl" : "ltr";
}

export const reduced = matchMedia("(prefers-reduced-motion: reduce)");
