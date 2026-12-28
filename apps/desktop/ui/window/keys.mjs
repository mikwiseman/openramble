// Keyboard event helpers that work across layouts (English, Russian, German,
// French) without breaking typing, AltGr, dead keys, or Caps Lock.

/** Whether AltGr is active on the event (Linux sets AltGraph; Windows also sets Ctrl+Alt). */
export const isAltGraph = (event) => Boolean(event?.getModifierState?.("AltGraph"));

// A key can belong to the input method even before composition starts.
const isTaken = (event) => event.keyCode === 229 || event.key === "Process";

/** Navigation and editing keys allow Shift, and in a few places also Ctrl. */
export function isActionKey(event) {
  if (!event || event.isComposing || isTaken(event) || event.altKey || event.metaKey || isAltGraph(event)) return false;
  // Focus can move to a new action or editor before Enter comes up.
  return event.key !== "Enter" || !event.repeat;
}
export const isPlainKey = (event) => isActionKey(event) && !event.ctrlKey;

/**
 * The Latin letter a shortcut means, independent of keyboard layout.
 * Latin layouts (such as German QWERTZ and French AZERTY) follow `event.key`
 * so swapped keys keep their printed letters; non-Latin layouts (such as
 * Russian) fall back to the physical `Key[A-Z]` code. What else a Latin layout
 * has there (French `,` on KeyM, `à` on KeyZ in Bépo) and dead keys return "".
 */
export function latinLetter(event) {
  if (!event) return "";
  const key = event.key ?? "";
  if (key === "Dead") return "";
  if (/^[a-z]$/i.test(key)) return key.toLowerCase();
  if (/^(?!\p{Cc})[\p{Script=Latin}\p{Script=Common}]$/u.test(key)) return "";
  const match = /^Key([A-Z])$/.exec(event.code ?? "");
  return match ? match[1].toLowerCase() : "";
}

/**
 * The Latin letter of a plain Ctrl+<letter> shortcut (no Alt, Shift, Meta, or
 * AltGr), or "" otherwise. Page shortcuts wait for composition to finish.
 * Window commands still work unless the input method owns this very key.
 */
export function ctrlLetter(event, scope = "page") {
  if (!event || isTaken(event) || (event.isComposing && scope !== "window")) return "";
  if (!event.ctrlKey || event.altKey || event.shiftKey || event.metaKey || isAltGraph(event)) return "";
  return latinLetter(event);
}

/**
 * Web view shortcuts that do not belong to Ramble (reload, print, find next,
 * save, view source, downloads, DevTools, history navigation).
 */
export function isWebViewKey(event, scope = "page") {
  // The window must still block reload and print while the input method writes.
  if (!event || (event.isComposing && scope !== "window")) return false;
  if (["F3", "F5", "F7", "F12"].includes(event.key)) return !isTaken(event) && !isAltGraph(event);
  if (event.altKey && !event.ctrlKey && !event.metaKey && !isAltGraph(event) && ["ArrowLeft", "ArrowRight"].includes(event.key)) return true;
  if (event.ctrlKey && !event.altKey && !event.metaKey && !isAltGraph(event)) {
    const letter = latinLetter(event);
    return Boolean(letter && (event.shiftKey ? "rgij" : "rpgsuj").includes(letter));
  }
  return false;
}

/**
 * Whether `event` types a character of the person's own keyboard (for menu
 * typeahead, where the person's layout letter is meant rather than a chord).
 * Allows Windows AltGr (Ctrl+Alt with AltGraph) and French shifted digits,
 * while ignoring Ctrl, Alt, Ctrl+Alt, Meta, Space, dead keys and IME input.
 */
export function isTypedKey(event) {
  if (!event || event.isComposing || isTaken(event) || event.metaKey) return false;
  const key = event.key ?? "";
  if (key.length !== 1 || key === " ") return false;
  const isAltGr = event.ctrlKey && event.altKey && isAltGraph(event);
  return isAltGr || (!event.ctrlKey && !event.altKey);
}
