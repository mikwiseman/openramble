// Keyboard shortcuts across English, Russian, German and French layouts.
//
//   node --test apps/desktop/tests/keys.test.mjs < /dev/null

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { ctrlLetter, isAltGraph, isPlainKey, isTypedKey, isWebViewKey, latinLetter } from "../ui/window/keys.mjs";

/** Builds a KeyboardEvent-shaped object, including getModifierState. */
const key = ({
  key: k = "",
  code = "",
  ctrlKey = false,
  altKey = false,
  shiftKey = false,
  metaKey = false,
  isComposing = false,
  altGraph = false,
  capsLock = false,
} = {}) => ({
  key: k,
  code,
  ctrlKey,
  altKey,
  shiftKey,
  metaKey,
  isComposing,
  getModifierState: (name) => (name === "AltGraph" ? altGraph : name === "CapsLock" ? capsLock : false),
});

const ctrl = (more) => key({ ctrlKey: true, ...more });
/** Windows AltGr sets both ctrlKey and altKey together with AltGraph. */
const winAltGr = (more) => key({ ctrlKey: true, altKey: true, altGraph: true, ...more });
/** Linux X11/WebKitGTK AltGr sets AltGraph without ctrlKey or altKey. */
const linuxAltGr = (more) => key({ altGraph: true, ...more });
/** Real Ctrl+Alt chord (not AltGr): AltGraph is false. */
const ctrlAlt = (more) => key({ ctrlKey: true, altKey: true, altGraph: false, ...more });

// ---------- Ctrl+<letter> shortcuts across English, Russian, German, French ----------

test("every Ctrl+<letter> shortcut resolves identically on English and Russian layouts", () => {
  const pairs = [
    ["a", "ф", "Ф", "KeyA"],
    ["c", "с", "С", "KeyC"],
    ["f", "а", "А", "KeyF"],
    ["k", "л", "Л", "KeyK"],
    ["n", "т", "Т", "KeyN"],
    ["z", "я", "Я", "KeyZ"],
  ];
  for (const [latin, ruLower, ruUpper, code] of pairs) {
    assert.equal(ctrlLetter(ctrl({ key: latin, code })), latin, `en ${latin}`);
    assert.equal(ctrlLetter(ctrl({ key: latin.toUpperCase(), code, capsLock: true })), latin, `en CapsLock ${latin}`);
    assert.equal(ctrlLetter(ctrl({ key: ruLower, code })), latin, `ru ${ruLower}`);
    assert.equal(ctrlLetter(ctrl({ key: ruUpper, code, capsLock: true })), latin, `ru CapsLock ${ruUpper}`);
  }
  // Control characters or Unidentified from older web views still fall back to Key[A-Z].
  assert.equal(ctrlLetter(ctrl({ key: "\x06", code: "KeyF" })), "f");
  assert.equal(ctrlLetter(ctrl({ key: "Unidentified", code: "KeyZ" })), "z");
  // Russian letters on punctuation keys never masquerade as Latin shortcuts.
  for (const [ru, code] of [["ж", "Semicolon"], ["х", "BracketLeft"], ["ъ", "BracketRight"], ["э", "Quote"], ["б", "Comma"], ["ю", "Period"], ["ё", "Backquote"]]) {
    assert.equal(ctrlLetter(ctrl({ key: ru, code })), "", `ru ${ru} (${code})`);
  }
});

test("German QWERTZ follows the printed Z and Y rather than physical QWERTY", () => {
  assert.equal(ctrlLetter(ctrl({ key: "z", code: "KeyY" })), "z");
  assert.equal(ctrlLetter(ctrl({ key: "Z", code: "KeyY", capsLock: true })), "z");
  assert.equal(ctrlLetter(ctrl({ key: "y", code: "KeyZ" })), "y");
  assert.equal(ctrlLetter(ctrl({ key: "Y", code: "KeyZ", capsLock: true })), "y");
  for (const [de, code] of [["ü", "BracketLeft"], ["ö", "Semicolon"], ["ä", "Quote"], ["ß", "Minus"]]) {
    assert.equal(ctrlLetter(ctrl({ key: de, code })), "", `de ${de}`);
  }
});

test("French AZERTY follows printed A, Q, Z, W, M and ignores comma on physical KeyM", () => {
  assert.equal(ctrlLetter(ctrl({ key: "a", code: "KeyQ" })), "a");
  assert.equal(ctrlLetter(ctrl({ key: "A", code: "KeyQ", capsLock: true })), "a");
  assert.equal(ctrlLetter(ctrl({ key: "q", code: "KeyA" })), "q");
  assert.equal(ctrlLetter(ctrl({ key: "z", code: "KeyW" })), "z");
  assert.equal(ctrlLetter(ctrl({ key: "w", code: "KeyZ" })), "w");
  assert.equal(ctrlLetter(ctrl({ key: "m", code: "Semicolon" })), "m");
  // Comma and question mark sit on physical KeyM in French AZERTY: never treat as Ctrl+M.
  assert.equal(latinLetter(ctrl({ key: ",", code: "KeyM" })), "");
  assert.equal(latinLetter(ctrl({ key: "?", code: "KeyM", shiftKey: true })), "");
  assert.equal(ctrlLetter(ctrl({ key: ",", code: "KeyM" })), "");
});

test("a letter with a mark on a Latin layout is itself, and not the English letter of its place", () => {
  // German Neo and Bone, French Bépo (its newer form has a ’ where English has the N).
  for (const [key, code] of [["ü", "KeyZ"], ["ä", "KeyC"], ["ü", "KeyC"], ["à", "KeyZ"], ["É", "KeyW"], ["’", "KeyN"]]) {
    assert.equal(ctrlLetter(ctrl({ key, code })), "", `${key} (${code})`);
  }
  // Letters and vowel signs of other scripts still mean the place of the key.
  for (const [key, code, latin] of [["я", "KeyZ", "z"], ["ζ", "KeyZ", "z"], ["ז", "KeyZ", "z"], ["ि", "KeyF", "f"], ["ฟ", "KeyA", "a"], ["ㅜ", "KeyN", "n"]]) {
    assert.equal(ctrlLetter(ctrl({ key, code })), latin, `${key} (${code})`);
  }
});

test("French shifted number keys and unshifted top-row symbols never masquerade as letter chords", () => {
  const topRow = [
    ["&", "1", "Digit1"], ["é", "2", "Digit2"], ['"', "3", "Digit3"], ["'", "4", "Digit4"], ["(", "5", "Digit5"],
    ["-", "6", "Digit6"], ["è", "7", "Digit7"], ["_", "8", "Digit8"], ["ç", "9", "Digit9"], ["à", "0", "Digit0"],
  ];
  for (const [unshifted, digit, code] of topRow) {
    assert.equal(ctrlLetter(ctrl({ key: unshifted, code })), "", `fr Ctrl+${unshifted}`);
    assert.equal(ctrlLetter(ctrl({ key: digit, code, shiftKey: true })), "", `fr Ctrl+Shift+${digit}`);
    assert.equal(ctrlLetter(ctrl({ key: digit, code, capsLock: true })), "", `fr Windows CapsLock Ctrl+${digit}`);
    assert.equal(isWebViewKey(ctrl({ key: unshifted, code })), false, `webview fr Ctrl+${unshifted}`);
    assert.equal(isWebViewKey(ctrl({ key: digit, code, shiftKey: true })), false, `webview fr Ctrl+Shift+${digit}`);
  }
});

// ---------- AltGr, Ctrl+Alt, Shift, Meta, dead keys, Caps Lock ----------

test("AltGr (Windows and Linux), Ctrl+Alt, Shift and Meta never fire Ctrl+<letter> shortcuts", () => {
  for (const sample of [
    winAltGr({ key: "@", code: "KeyQ" }),
    winAltGr({ key: "€", code: "KeyE" }),
    winAltGr({ key: "ą", code: "KeyA" }),
    winAltGr({ key: "ć", code: "KeyC" }),
    winAltGr({ key: "ż", code: "KeyZ" }),
    winAltGr({ key: "a", code: "KeyA" }),
    linuxAltGr({ key: "€", code: "KeyE" }),
    linuxAltGr({ key: "a", code: "KeyA" }),
    key({ key: "f", code: "KeyF", ctrlKey: true, altGraph: true }), // Linux Ctrl+AltGr+F
    key({ key: "а", code: "KeyF", ctrlKey: true, altGraph: true }), // Linux Russian Ctrl+AltGr+А
    ctrlAlt({ key: "a", code: "KeyA" }),
    ctrlAlt({ key: "f", code: "KeyF" }),
    ctrlAlt({ key: "z", code: "KeyZ" }),
    ctrlAlt({ key: "а", code: "KeyF" }),
    ctrl({ key: "A", code: "KeyA", shiftKey: true }),
    ctrl({ key: "Z", code: "KeyZ", shiftKey: true }),
    ctrl({ key: "z", code: "KeyZ", metaKey: true }),
    ctrl({ key: "f", code: "KeyF", metaKey: true }),
  ]) {
    assert.equal(ctrlLetter(sample), "", JSON.stringify(sample));
  }
});

test("dead keys and missing event.code are handled safely", () => {
  assert.equal(latinLetter(key({ key: "Dead", code: "BracketLeft" })), "");
  assert.equal(latinLetter(ctrl({ key: "Dead", code: "KeyF" })), "");
  assert.equal(ctrlLetter(ctrl({ key: "Dead", code: "KeyF" })), "");
  // Missing or non-Key codes never throw or return multi-letter garbage.
  assert.equal(latinLetter({ key: "а" }), "");
  assert.equal(latinLetter({ key: "Enter", code: "Enter" }), "");
  assert.equal(latinLetter({ key: "Escape", code: "Escape" }), "");
  assert.equal(latinLetter(null), "");
});

test("dead keys, IME composition and missing event.code are handled safely", () => {
  assert.equal(ctrlLetter(ctrl({ key: "f", code: "KeyF", isComposing: true })), "");
  assert.equal(ctrlLetter(ctrl({ key: "а", code: "KeyF", isComposing: true })), "");
  for (const key of ["Dead", "Process", "Unidentified"]) {
    assert.equal(ctrlLetter(ctrl({ key })), "");
    assert.equal(ctrlLetter(ctrl({ key }), "window"), "");
  }
});

test("while an input method writes, a chord is still a chord and the web view still gets none of its own", () => {
  for (const [en, ru, code] of [["f", "а", "KeyF"], ["n", "т", "KeyN"], ["k", "л", "KeyK"]]) {
    assert.equal(ctrlLetter(ctrl({ key: en, code, isComposing: true }), "window"), en);
    assert.equal(ctrlLetter(ctrl({ key: ru, code, isComposing: true }), "window"), en);
  }
  for (const [en, ru, code] of [["r", "к", "KeyR"], ["p", "з", "KeyP"], ["s", "ы", "KeyS"]]) {
    assert.equal(isWebViewKey(ctrl({ key: en, code, isComposing: true }), "window"), true, en);
    assert.equal(isWebViewKey(ctrl({ key: ru, code, isComposing: true }), "window"), true, ru);
  }
});

test("a key that the input method took for itself is no chord", () => {
  // Its number is 229 in every browser. Chromium names it Process, others may still say the letter.
  for (const code of ["KeyF", "KeyK", "KeyN", "KeyZ", "KeyC", "KeyA"]) {
    assert.equal(ctrlLetter({ ...ctrl({ key: "Process", code }), keyCode: 229 }), "", code);
    assert.equal(ctrlLetter({ ...ctrl({ key: "Process", code }), keyCode: 229 }, "window"), "", code);
    assert.equal(ctrlLetter({ ...ctrl({ key: code.at(-1).toLowerCase(), code, isComposing: true }), keyCode: 229 }), "", code);
  }
  assert.equal(isWebViewKey({ ...ctrl({ key: "Process", code: "KeyR" }), keyCode: 229 }), true, "it never loads the window again");
});

test("the input method can own a key before composition starts", () => {
  assert.equal(ctrlLetter(ctrl({ key: "Process", code: "KeyN" })), "");
  assert.equal(isWebViewKey({ key: "F7", keyCode: 229 }), false);
  for (const state of [{ isComposing: true }, { keyCode: 229 }]) {
    assert.equal(isPlainKey({ key: "Delete", ...state }), false);
    assert.equal(isTypedKey({ key: "a", ...state }), false);
  }
});

// ---------- Web view blocked shortcuts ----------

test("web view keys are blocked on English, Russian, German and French, with or without Caps Lock", () => {
  for (const [en, ru, code] of [
    ["r", "к", "KeyR"], ["p", "з", "KeyP"], ["g", "п", "KeyG"],
    ["s", "ы", "KeyS"], ["u", "г", "KeyU"], ["j", "о", "KeyJ"],
  ]) {
    assert.equal(isWebViewKey(ctrl({ key: en, code })), true, `en Ctrl+${en}`);
    assert.equal(isWebViewKey(ctrl({ key: en.toUpperCase(), code, capsLock: true })), true, `en CapsLock Ctrl+${en}`);
    assert.equal(isWebViewKey(ctrl({ key: ru, code })), true, `ru Ctrl+${ru}`);
    assert.equal(isWebViewKey(ctrl({ key: ru.toUpperCase(), code, capsLock: true })), true, `ru CapsLock Ctrl+${ru}`);
  }
  for (const [en, ru, code] of [["R", "К", "KeyR"], ["G", "П", "KeyG"], ["I", "Ш", "KeyI"], ["J", "О", "KeyJ"]]) {
    assert.equal(isWebViewKey(ctrl({ key: en, code, shiftKey: true })), true, `en Ctrl+Shift+${en}`);
    assert.equal(isWebViewKey(ctrl({ key: en.toLowerCase(), code, shiftKey: true, capsLock: true })), true, `en CapsLock Ctrl+Shift+${en}`);
    assert.equal(isWebViewKey(ctrl({ key: ru, code, shiftKey: true })), true, `ru Ctrl+Shift+${ru}`);
    assert.equal(isWebViewKey(ctrl({ key: ru.toLowerCase(), code, shiftKey: true, capsLock: true })), true, `ru CapsLock Ctrl+Shift+${ru}`);
  }
  for (const fn of ["F3", "F5", "F7", "F12"]) assert.equal(isWebViewKey(key({ key: fn, code: fn })), true, fn);
  for (const dir of ["ArrowLeft", "ArrowRight"]) assert.equal(isWebViewKey(key({ key: dir, code: dir, altKey: true })), true, dir);
});

test("AltGr, Ctrl+Alt and non-webview keys are never blocked by isWebViewKey", () => {
  for (const sample of [
    winAltGr({ key: "ś", code: "KeyS" }),
    winAltGr({ key: "€", code: "KeyE" }),
    winAltGr({ key: "r", code: "KeyR" }),
    winAltGr({ key: "ArrowLeft", code: "ArrowLeft" }),
    linuxAltGr({ key: "ś", code: "KeyS" }),
    linuxAltGr({ key: "ArrowLeft", code: "ArrowLeft" }),
    key({ key: "r", code: "KeyR", ctrlKey: true, altGraph: true }),
    key({ key: "к", code: "KeyR", ctrlKey: true, altGraph: true }),
    ctrlAlt({ key: "r", code: "KeyR" }),
    ctrlAlt({ key: "ArrowLeft", code: "ArrowLeft" }),
    key({ key: "ArrowLeft", code: "ArrowLeft", altKey: true, metaKey: true }),
    ctrl({ key: "r", code: "KeyR", metaKey: true }),
    ctrl({ key: "b", code: "KeyB" }),
    ctrl({ key: "a", code: "KeyA" }),
    ctrl({ key: "v", code: "KeyV", shiftKey: true }),
    ctrl({ key: "Dead", code: "KeyR" }),
    key({ key: "F4", code: "F4", altKey: true }),
  ]) {
    assert.equal(isWebViewKey(sample), false, JSON.stringify(sample));
  }
});

// ---------- Menu typeahead: the person's own letter is meant ----------

test("menu typeahead accepts the person's own layout characters, French shifted digits, and AltGr, not shortcuts or dead keys", () => {
  // Own layout letters (EN, RU, DE, FR) including Caps Lock and composed dead-key result.
  for (const sample of [
    key({ key: "d", code: "KeyD" }),
    key({ key: "р", code: "KeyH" }),
    key({ key: "Р", code: "KeyH", capsLock: true }),
    key({ key: "ä", code: "Quote" }),
    key({ key: "é", code: "Digit2" }), // French unshifted top row
    key({ key: "1", code: "Digit1", shiftKey: true }), // French shifted digit
    key({ key: "2", code: "Digit2", capsLock: true }), // French Windows Caps Lock digit
    key({ key: "ê", code: "KeyE" }), // character produced after French/German dead ^
    winAltGr({ key: "€", code: "KeyE" }),
    winAltGr({ key: "@", code: "KeyQ" }),
    winAltGr({ key: "#", code: "Digit3" }),
    linuxAltGr({ key: "€", code: "KeyE" }),
    linuxAltGr({ key: "#", code: "Digit3" }),
  ]) {
    assert.equal(isTypedKey(sample), true, JSON.stringify(sample));
  }
  // Shortcuts, Space, dead key press, IME composition and named keys are never typeahead.
  for (const sample of [
    key({ key: " ", code: "Space" }),
    key({ key: "Dead", code: "BracketLeft" }),
    key({ key: "Process", code: "KeyA" }),
    key({ key: "a", code: "KeyA", isComposing: true }),
    ctrl({ key: "f", code: "KeyF" }),
    ctrl({ key: "а", code: "KeyF" }),
    key({ key: "d", code: "KeyD", altKey: true }),
    key({ key: "d", code: "KeyD", metaKey: true }),
    ctrlAlt({ key: "s", code: "KeyS" }),
    key({ key: "Enter", code: "Enter" }),
    key({ key: "Escape", code: "Escape" }),
    key({ key: "ArrowDown", code: "ArrowDown" }),
  ]) {
    assert.equal(isTypedKey(sample), false, JSON.stringify(sample));
  }
});

// ---------- Plain keys (no Ctrl, Alt, Meta, AltGr; Shift allowed) ----------

test("isPlainKey allows plain and Shift-modified keys, and rejects Ctrl, Alt, Meta and AltGr", () => {
  assert.equal(isPlainKey(key({ key: "ArrowDown" })), true);
  assert.equal(isPlainKey(key({ key: "ArrowDown", shiftKey: true })), true);
  assert.equal(isPlainKey(key({ key: " ", code: "Space" })), true);
  assert.equal(isPlainKey(key({ key: "F2", code: "F2" })), true);
  assert.equal(isPlainKey(key({ key: "Delete", code: "Delete" })), true);
  assert.equal(isPlainKey(key({ key: " ", code: "Space", ctrlKey: true })), false);
  assert.equal(isPlainKey(key({ key: " ", code: "Space", altKey: true })), false);
  assert.equal(isPlainKey(key({ key: "F2", code: "F2", altKey: true })), false);
  assert.equal(isPlainKey(key({ key: "Delete", code: "Delete", ctrlKey: true, altKey: true })), false);
  assert.equal(isPlainKey(key({ key: "Enter", code: "Enter", metaKey: true })), false);
  assert.equal(isPlainKey(winAltGr({ key: " ", code: "Space" })), false);
  assert.equal(isPlainKey(linuxAltGr({ key: "Enter", code: "Enter" })), false);
  assert.equal(isAltGraph(winAltGr({})), true);
  assert.equal(isAltGraph(linuxAltGr({})), true);
  assert.equal(isAltGraph(ctrlAlt({})), false);
});

// ---------- Wiring in the window's JavaScript ----------

const readWindow = (name) => readFileSync(new URL(`../ui/window/${name}`, import.meta.url), "utf8");

test("every shortcut handler uses keys.mjs rather than ad-hoc key/code comparisons", () => {
  const frame = readWindow("frame.js");
  const side = readWindow("side.js");
  const dictionary = readWindow("dictionary.js");
  const controls = readWindow("controls.js");

  assert.match(frame, /from "\.\/keys\.mjs"/);
  assert.doesNotMatch(frame, /\.replace\(\/\^Key\/,\s*""\)/);
  assert.match(side, /from "\.\/keys\.mjs"/);
  assert.doesNotMatch(side, /event\.code === "KeyA"/);
  assert.match(dictionary, /from "\.\/keys\.mjs"/);
  assert.doesNotMatch(dictionary, /event\.code !== "KeyZ"/);
  assert.match(controls, /from "\.\/keys\.mjs"/);
  assert.match(controls, /isTypedKey\(event\)/);
  // Ctrl+C on marked words is handled in keydown so Russian Ctrl+С works on Linux WebKitGTK too.
  assert.match(frame, /letter === "c"[\s\S]{0,160}getSelection\(\)/);
  assert.doesNotMatch(frame, /letter === "c" && getSelection\(\)\.isCollapsed/);
});
