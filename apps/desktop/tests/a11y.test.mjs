// Screen-reader semantics, states, live announcements, focus retention, and
// language-table hygiene for the desktop window and the floating dictation line:
//
//   node --test apps/desktop/tests/a11y.test.mjs < /dev/null

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { after, test } from "node:test";
// The page's own timers keep nobody waiting (see below). A test that waits for one waits by this.
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";

import { words } from "../ui/l10n.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const english = JSON.parse(read("../src-tauri/l10n/en.json"));
const russian = JSON.parse(read("../src-tauri/l10n/ru.json"));
const notes = JSON.parse(read("../src-tauri/l10n/notes.json"));

const pageOf = (language = "en", strings = english) => ({
  language,
  locale: language === "ru" ? "ru-RU" : "en-US",
  direction: language === "he" ? "rtl" : "ltr",
  strings: { ...english, ...strings },
  languages: [
    { code: "en", name: "English" },
    { code: "ru", name: "Русский" },
    { code: "de", name: "Deutsch" },
  ],
});

// ---------- minimal browser-like DOM for pure Node execution ----------

function createDom() {
  const listeners = new Map();
  const rafQueue = [];
  let rafId = 0;

  const kebab = (name) => name.replace(/[A-Z]/g, (ch) => `-${ch.toLowerCase()}`);
  const camel = (name) => name.replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());

  class FakeEvent {
    constructor(type, init = {}) {
      this.type = type;
      this.defaultPrevented = false;
      this.propagationStopped = false;
      this.target = null;
      Object.assign(this, init);
    }
    preventDefault() {
      this.defaultPrevented = true;
    }
    stopPropagation() {
      this.propagationStopped = true;
    }
    stopImmediatePropagation() {
      this.propagationStopped = true;
    }
  }

  class FakeNode {
    constructor(nodeType) {
      this.nodeType = nodeType;
      this.parentNode = null;
      this.childNodes = [];
    }
    get parentElement() {
      return this.parentNode?.nodeType === 1 ? this.parentNode : null;
    }
    get isConnected() {
      let cur = this;
      while (cur) {
        if (cur === doc.documentElement) return true;
        cur = cur.parentNode;
      }
      return false;
    }
    get firstChild() {
      return this.childNodes[0] ?? null;
    }
    get lastChild() {
      return this.childNodes.at(-1) ?? null;
    }
    get nextSibling() {
      if (!this.parentNode) return null;
      const i = this.parentNode.childNodes.indexOf(this);
      return i >= 0 ? (this.parentNode.childNodes[i + 1] ?? null) : null;
    }
    get children() {
      return this.childNodes.filter((n) => n.nodeType === 1);
    }
    get childElementCount() {
      return this.children.length;
    }
    get lastElementChild() {
      return this.children.at(-1) ?? null;
    }
    hasChildNodes() {
      return this.childNodes.length > 0;
    }
    contains(other) {
      if (other && !other.nodeType && other !== doc) throw new TypeError("parameter 1 is not of type 'Node'"); // as a browser does
      let cur = other;
      while (cur) {
        if (cur === this) return true;
        cur = cur.parentNode;
      }
      return false;
    }
    remove() {
      if (!this.parentNode) return;
      const hadFocus = this.contains(doc.activeElement);
      const list = this.parentNode.childNodes;
      const idx = list.indexOf(this);
      if (idx >= 0) list.splice(idx, 1);
      this.parentNode = null;
      if (hadFocus) doc.activeElement = doc.body;
    }
  }

  class FakeText extends FakeNode {
    constructor(data) {
      super(3);
      this.data = String(data);
    }
    get length() {
      return this.data.length;
    }
    get textContent() {
      return this.data;
    }
    set textContent(v) {
      this.data = String(v ?? "");
    }
    cloneNode() {
      return new FakeText(this.data);
    }
  }

  function matchSimple(el, sel) {
    if (el.nodeType !== 1) return false;
    let rest = sel.trim();
    const notMatches = [];
    rest = rest.replace(/:not\(([^)]+)\)/g, (_, inner) => {
      notMatches.push(inner);
      return "";
    });
    for (const neg of notMatches) {
      if (neg.split(",").some((part) => matchSimple(el, part))) return false;
    }
    if (rest.includes(":disabled")) {
      if (!el.disabled) return false;
      rest = rest.replace(":disabled", "");
    }
    if (rest.includes(":focus-visible")) {
      if (doc.activeElement !== el) return false;
      rest = rest.replace(":focus-visible", "");
    }
    const attrs = [];
    rest = rest.replace(/\[([^\]=]+)(?:=(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\]/g, (_, name, dq, sq, bare) => {
      attrs.push([name.trim(), dq ?? sq ?? bare]);
      return "";
    });
    for (const [name, expected] of attrs) {
      if (!el.hasAttribute(name)) return false;
      if (expected !== undefined && el.getAttribute(name) !== expected) return false;
    }
    const ids = [...rest.matchAll(/#([A-Za-z0-9_-]+)/g)].map((m) => m[1]);
    rest = rest.replace(/#[A-Za-z0-9_-]+/g, "");
    for (const id of ids) if (el.id !== id) return false;
    const classes = [...rest.matchAll(/\.([A-Za-z0-9_-]+)/g)].map((m) => m[1]);
    rest = rest.replace(/\.[A-Za-z0-9_-]+/g, "");
    for (const cls of classes) if (!el.classList.contains(cls)) return false;
    const tag = rest.trim();
    if (tag && tag !== "*" && el.localName !== tag.toLowerCase()) return false;
    return true;
  }

  function matchSelector(el, selector) {
    for (const branch of selector.split(",")) {
      const tokens = branch.trim().split(/\s*(>)\s*|\s+/).filter(Boolean);
      let idx = tokens.length - 1;
      let cur = el;
      let ok = matchSimple(cur, tokens[idx]);
      idx -= 1;
      while (ok && idx >= 0) {
        if (tokens[idx] === ">") {
          idx -= 1;
          cur = cur.parentElement;
          ok = Boolean(cur && matchSimple(cur, tokens[idx]));
          idx -= 1;
        } else {
          let p = cur.parentElement;
          ok = false;
          while (p) {
            if (matchSimple(p, tokens[idx])) {
              cur = p;
              ok = true;
              break;
            }
            p = p.parentElement;
          }
          idx -= 1;
        }
      }
      if (ok) return true;
    }
    return false;
  }

  const dropFocusIfUnusable = (node) => {
    if (!doc.activeElement || doc.activeElement === doc.body) return;
    let cur = doc.activeElement;
    if (!cur.isConnected) {
      doc.activeElement = doc.body;
      return;
    }
    while (cur && cur.nodeType === 1) {
      if (cur.hidden || cur.inert || cur.disabled) {
        doc.activeElement = doc.body;
        return;
      }
      cur = cur.parentElement;
    }
    void node;
  };

  class FakeElement extends FakeNode {
    constructor(tag) {
      super(1);
      this.localName = tag.toLowerCase();
      this.tagName = tag.toUpperCase();
      this._attrs = new Map();
      this._events = new Map();
      this._classes = new Set();
      this._value = "";
      this._checked = false;
      this.scrollTop = 0;
      this.scrollHeight = 100;
      this.clientHeight = 100;
      this.clientWidth = 400;
      this.offsetWidth = 100;
      this.offsetHeight = 36;
      this.style = new Proxy(
        {
          setProperty(k, v) { this[k] = String(v); },
          getPropertyValue(k) { return this[k] ?? ""; },
        },
        {
          get: (t, p) => t[p] ?? "",
          set: (t, p, v) => ((t[p] = v), true),
        },
      );
      this.classList = {
        add: (...names) => {
          for (const n of names) if (n) this._classes.add(n);
          this._syncClass();
        },
        remove: (...names) => {
          for (const n of names) this._classes.delete(n);
          this._syncClass();
        },
        toggle: (name, force) => {
          const on = force === undefined ? !this._classes.has(name) : Boolean(force);
          if (on) this._classes.add(name);
          else this._classes.delete(name);
          this._syncClass();
          return on;
        },
        contains: (name) => this._classes.has(name),
        [Symbol.iterator]: () => this._classes[Symbol.iterator](),
      };
      this.dataset = new Proxy({}, {
        get: (_, prop) => this._attrs.get(`data-${kebab(String(prop))}`),
        set: (_, prop, val) => {
          this.setAttribute(`data-${kebab(String(prop))}`, String(val));
          return true;
        },
        deleteProperty: (_, prop) => {
          this.removeAttribute(`data-${kebab(String(prop))}`);
          return true;
        },
      });
    }
    _syncClass() {
      const value = [...this._classes].join(" ");
      if (value) this._attrs.set("class", value);
      else this._attrs.delete("class");
    }
    get className() {
      return [...this._classes].join(" ");
    }
    set className(val) {
      this._classes = new Set(String(val ?? "").split(/\s+/).filter(Boolean));
      this._syncClass();
    }
    get id() { return this.getAttribute("id") ?? ""; }
    set id(v) { this.setAttribute("id", String(v)); }
    get title() { return this.getAttribute("title") ?? ""; }
    set title(v) {
      if (v === "" || v === undefined || v === null) this.removeAttribute("title");
      else this.setAttribute("title", String(v));
    }
    get lang() { return this.getAttribute("lang") ?? ""; }
    set lang(v) { this.setAttribute("lang", String(v)); }
    get dir() { return this.getAttribute("dir") ?? ""; }
    set dir(v) { this.setAttribute("dir", String(v)); }
    get type() { return this.getAttribute("type") ?? ""; }
    set type(v) { this.setAttribute("type", String(v)); }
    get placeholder() { return this.getAttribute("placeholder") ?? ""; }
    set placeholder(v) { this.setAttribute("placeholder", String(v)); }
    get autocomplete() { return this.getAttribute("autocomplete") ?? ""; }
    set autocomplete(v) { this.setAttribute("autocomplete", String(v)); }
    get spellcheck() { return this.getAttribute("spellcheck") !== "false"; }
    set spellcheck(v) { this.setAttribute("spellcheck", String(Boolean(v))); }
    get rows() { return Number(this.getAttribute("rows") ?? 2); }
    set rows(v) { this.setAttribute("rows", String(v)); }
    get value() { return this._value; }
    set value(v) { this._value = String(v ?? ""); }
    get checked() { return this._checked; }
    set checked(v) { this._checked = Boolean(v); }
    get hidden() { return this.hasAttribute("hidden"); }
    set hidden(v) {
      this.toggleAttribute("hidden", Boolean(v));
      if (v) dropFocusIfUnusable(this);
    }
    get disabled() { return this.hasAttribute("disabled"); }
    set disabled(v) {
      this.toggleAttribute("disabled", Boolean(v));
      if (v) dropFocusIfUnusable(this);
    }
    get inert() { return this.hasAttribute("inert"); }
    set inert(v) {
      this.toggleAttribute("inert", Boolean(v));
      if (v) dropFocusIfUnusable(this);
    }
    get tabIndex() {
      if (this.hasAttribute("tabindex")) return Number(this.getAttribute("tabindex"));
      return ["button", "input", "textarea", "select", "a"].includes(this.localName) ? 0 : -1;
    }
    set tabIndex(v) { this.setAttribute("tabindex", String(v)); }
    get textContent() {
      return this.childNodes.map((n) => n.textContent).join("");
    }
    set textContent(v) {
      const hadFocus = this.contains(doc.activeElement) && doc.activeElement !== this;
      for (const c of this.childNodes) c.parentNode = null;
      this.childNodes = v === "" || v === null || v === undefined ? [] : [new FakeText(v)];
      if (this.childNodes[0]) this.childNodes[0].parentNode = this;
      if (hadFocus) doc.activeElement = doc.body;
    }
    setAttribute(name, value) {
      const key = name.toLowerCase();
      if (key === "class") {
        this.className = value;
        return;
      }
      this._attrs.set(key, String(value));
      if (["hidden", "disabled", "inert"].includes(key)) dropFocusIfUnusable(this);
    }
    getAttribute(name) {
      const key = name.toLowerCase();
      return this._attrs.has(key) ? this._attrs.get(key) : null;
    }
    removeAttribute(name) {
      const key = name.toLowerCase();
      if (key === "class") this._classes.clear();
      this._attrs.delete(key);
    }
    hasAttribute(name) {
      return this._attrs.has(name.toLowerCase());
    }
    toggleAttribute(name, force) {
      const on = force === undefined ? !this.hasAttribute(name) : Boolean(force);
      if (on) this.setAttribute(name, "");
      else this.removeAttribute(name);
      return on;
    }
    _toNode(item) {
      if (item instanceof FakeNode) {
        item.remove();
        return item;
      }
      return new FakeText(item);
    }
    append(...items) {
      for (const item of items) {
        if (item === undefined || item === null || item === false) continue;
        const n = this._toNode(item);
        n.parentNode = this;
        this.childNodes.push(n);
      }
    }
    prepend(...items) {
      for (const item of [...items].reverse()) {
        if (item === undefined || item === null || item === false) continue;
        const n = this._toNode(item);
        n.parentNode = this;
        this.childNodes.unshift(n);
      }
    }
    appendChild(child) {
      const n = this._toNode(child);
      n.parentNode = this;
      this.childNodes.push(n);
      return n;
    }
    insertBefore(child, ref) {
      if (!ref) return this.appendChild(child);
      const n = this._toNode(child);
      const idx = this.childNodes.indexOf(ref);
      n.parentNode = this;
      if (idx < 0) this.childNodes.push(n);
      else this.childNodes.splice(idx, 0, n);
      return n;
    }
    replaceChildren(...items) {
      const hadFocus = this.contains(doc.activeElement) && doc.activeElement !== this;
      for (const c of this.childNodes) c.parentNode = null;
      this.childNodes = [];
      this.append(...items);
      if (hadFocus && !this.contains(doc.activeElement)) doc.activeElement = doc.body;
    }
    replaceWith(...items) {
      if (!this.parentNode) return;
      const parent = this.parentNode;
      const hadFocus = this.contains(doc.activeElement);
      const idx = parent.childNodes.indexOf(this);
      this.parentNode = null;
      const nodes = items.filter((i) => i !== undefined && i !== null && i !== false).map((i) => {
        const n = parent._toNode(i);
        n.parentNode = parent;
        return n;
      });
      parent.childNodes.splice(idx, 1, ...nodes);
      if (hadFocus && !doc.activeElement?.isConnected) doc.activeElement = doc.body;
    }
    cloneNode(deep = false) {
      const copy = new FakeElement(this.localName);
      for (const [k, v] of this._attrs) copy.setAttribute(k, v);
      if (deep) copy.append(...this.childNodes.map((c) => c.cloneNode(true)));
      return copy;
    }
    matches(selector) {
      return matchSelector(this, selector);
    }
    closest(selector) {
      let cur = this;
      while (cur && cur.nodeType === 1) {
        if (cur.matches(selector)) return cur;
        cur = cur.parentElement;
      }
      return null;
    }
    querySelectorAll(selector) {
      const out = [];
      const walk = (node) => {
        for (const child of node.children) {
          if (child.matches(selector)) out.push(child);
          walk(child);
        }
      };
      walk(this);
      return out;
    }
    querySelector(selector) {
      return this.querySelectorAll(selector)[0] ?? null;
    }
    focus() {
      if (!this.isConnected || this.disabled) return;
      let cur = this;
      while (cur && cur.nodeType === 1) {
        if (cur.hidden || cur.inert) return;
        cur = cur.parentElement;
      }
      const prev = doc.activeElement;
      if (prev === this) return;
      doc.activeElement = this;
      if (prev && prev !== doc.body) prev.dispatchEvent(new FakeEvent("blur"));
      this.dispatchEvent(new FakeEvent("focus"));
      this.dispatchEvent(new FakeEvent("focusin"), true);
    }
    blur() {
      if (doc.activeElement === this) {
        doc.activeElement = doc.body;
        this.dispatchEvent(new FakeEvent("blur"));
      }
    }
    select() {}
    click() {
      if (this.disabled) return;
      this.dispatchEvent(new FakeEvent("click", { detail: 0 }), true);
    }
    scrollIntoView() {}
    scrollTo({ top = 0 } = {}) { this.scrollTop = top; }
    scrollBy({ top = 0 } = {}) { this.scrollTop += top; }
    setPointerCapture() {}
    hasPointerCapture() { return false; }
    getBoundingClientRect() {
      return { left: 0, top: 0, right: this.offsetWidth, bottom: this.offsetHeight, width: this.offsetWidth, height: this.offsetHeight };
    }
    getContext() {
      return {
        setTransform() {}, transform() {}, rotate() {}, rect() {}, clip() {}, clearRect() {}, scale() {}, fill() {}, save() {}, restore() {}, fillRect() {},
        beginPath() {}, moveTo() {}, lineTo() {}, quadraticCurveTo() {}, arc() {}, ellipse() {}, closePath() {},
        fillText() {}, stroke() {}, translate() {}, measureText: () => ({ width: 50 }),
        createLinearGradient: () => ({ addColorStop() {} }), createRadialGradient: () => ({ addColorStop() {} }),
        getImageData: () => ({ data: new Uint8ClampedArray(4) }),
      };
    }
    toBlob(cb) { cb(null); }
    addEventListener(type, fn, opts) {
      const capture = typeof opts === "boolean" ? opts : Boolean(opts?.capture);
      const list = this._events.get(type) ?? [];
      list.push({ fn, capture, once: Boolean(opts?.once) });
      this._events.set(type, list);
      if (opts?.signal) opts.signal.addEventListener("abort", () => this.removeEventListener(type, fn, capture));
    }
    removeEventListener(type, fn, opts) {
      const capture = typeof opts === "boolean" ? opts : Boolean(opts?.capture);
      const list = this._events.get(type);
      if (!list) return;
      this._events.set(type, list.filter((e) => e.fn !== fn || e.capture !== capture));
    }
    dispatchEvent(event, bubbles = false) {
      event.target = this;
      const chain = [];
      for (let cur = this; cur; cur = cur.parentNode) chain.push(cur);
      // The window sees key presses in capture, before the focused control.
      if (bubbles && event.type === "keydown" && chain.includes(doc)) {
        for (const listener of listeners.get("keydown") ?? []) {
          listener(event);
          if (event.propagationStopped) return !event.defaultPrevented;
        }
      }
      const run = (node, capture) => {
        const list = [...(node._events?.get(event.type) ?? [])];
        for (const entry of list) {
          if (entry.capture !== capture) continue;
          if (entry.once) node.removeEventListener(event.type, entry.fn, entry.capture);
          entry.fn.call(node, event);
          if (event.propagationStopped) return;
        }
      };
      if (bubbles) {
        for (const node of [...chain].reverse()) {
          run(node, true);
          if (event.propagationStopped) return !event.defaultPrevented;
        }
      }
      run(this, false);
      if (bubbles && !event.propagationStopped) {
        for (const node of chain.slice(1)) {
          run(node, false);
          if (event.propagationStopped) return !event.defaultPrevented;
        }
      }
      return !event.defaultPrevented;
    }
  }

  const html = new FakeElement("html");
  const head = new FakeElement("head");
  const body = new FakeElement("body");
  html.append(head, body);

  const doc = {
    documentElement: html,
    head,
    body,
    activeElement: body,
    hidden: false,
    _events: new Map(),
    createElement: (tag) => new FakeElement(tag),
    createTextNode: (text) => new FakeText(text),
    createRange: () => ({ setStart() {}, setEnd() {}, getClientRects: () => [new DOMRect(0, 0, 40, 20)] }),
    getElementById: (id) => html.querySelector(`#${id}`),
    querySelector: (sel) => html.querySelector(sel),
    querySelectorAll: (sel) => html.querySelectorAll(sel),
    addEventListener(type, fn, opts) { body.addEventListener(type, fn, opts); },
    removeEventListener(type, fn, opts) { body.removeEventListener(type, fn, opts); },
    dispatchEvent(ev) { return body.dispatchEvent(ev, true); },
  };
  html.parentNode = doc;

  const tauriEvents = new Map();
  const defaultInvoke = async (cmd) => {
    if (cmd === "l10n") return pageOf("en");
    if (cmd === "dictation_hotkey") return { id: "rightControl", code: "ControlRight" };
    if (cmd === "voice_of") return { seconds: 5, wind: [90, 60, 120, 80] };
    if (cmd === "recording_loudness") return [0.2, 0.4, 0.1];
    if (cmd === "get_meeting_transcript") return { utterances: [{ start: 0, end: 4, text: "Good morning", channel: "microphone" }, { start: 5, end: 9, text: "Hello", channel: "system" }], flags: [{ id: "f1", offset_ms: 5000, label: "Point" }] };
    if (cmd === "start_at_login") return false;
    if (cmd === "session_notices") return [];
    if (cmd === "model_report") return { ready: true, previousReady: false, problem: false, detail: null, downloadBytes: 0 };
    if (cmd === "preferences") return { coverHistory: false, keepDictations: "forever", solidSurfaces: false, toneProfile: "auto", mediaAutoPause: false, quieterSound: true, windowSize: "normal" };
    if (cmd === "dictation_history") return [];
    if (cmd === "list_meetings") return [];
    if (cmd === "platform_surface") return { os: "windows", win11: true, transparencyEnabled: true, canPauseMedia: true, canTurnDownSound: true, tray: true };
    if (cmd === "meetings_folder") return "C:\\Users\\test\\Ramble";
    if (cmd === "app_version") return "0.69.0";
    if (cmd === "numbers") return { words: 120, minutesSaved: 3, wordsPerMinute: 140, daysInARow: 4, today: 20261224, days: [0, 30, 90], year: [{ day: 20261224, words: 120, takes: 2 }] };
    if (cmd === "voice_lock_status") return { enabled: false, modelReady: true, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 };
    if (cmd === "microphones") return { chosen: null, missing: null, inUse: "USB-C Microphone", list: [{ id: "m1", name: "USB-C Microphone" }] };
    if (cmd === "microphone") return "ready";
    if (cmd === "dictionary") return [];
    if (cmd === "devices") return { devices: [], adding: false, nearby: [], asking: null, problem: null };
    if (cmd === "meeting_status") return { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false };
    if (cmd === "is_ordinary_word") return false;
    return null;
  };
  let invokeHandler = defaultInvoke;

  const win = {
    document: doc,
    innerWidth: 1080,
    innerHeight: 760,
    devicePixelRatio: 1,
    location: { search: "", href: "http://localhost/" },
    localStorage: {
      _m: new Map(),
      getItem(k) { return this._m.has(k) ? this._m.get(k) : null; },
      setItem(k, v) { this._m.set(k, String(v)); },
      removeItem(k) { this._m.delete(k); },
    },
    matchMedia: (query) => ({ matches: String(query).includes("reduced-motion"), addEventListener() {}, removeEventListener() {} }),
    getComputedStyle: () => ({
      color: "#000000",
      fontSize: "16px",
      fontFamily: "sans-serif",
      direction: "ltr",
      paddingInlineStart: "0px",
      getPropertyValue: (name) => (name.startsWith("--") && !name.includes("capsule") && !name.includes("fade") ? "#000000" : "0"),
    }),
    getSelection: () => ({ isCollapsed: true, toString: () => "" }),
    CSS: { escape: (s) => String(s).replace(/([^\w-])/g, "\\$1"), highlights: null },
    DOMRect: class { constructor(x = 0, y = 0, w = 0, h = 0) { Object.assign(this, { x, y, width: w, height: h, left: x, top: y, right: x + w, bottom: y + h }); } },
    Path2D: class { moveTo() {} lineTo() {} quadraticCurveTo() {} arc() {} ellipse() {} closePath() {} },
    ResizeObserver: class { observe() {} disconnect() {} },
    IntersectionObserver: class { observe() {} disconnect() {} },
    MutationObserver: class { observe() {} disconnect() {} },
    requestAnimationFrame: (fn) => {
      const id = (rafId += 1);
      rafQueue.push({ id, fn });
      return id;
    },
    cancelAnimationFrame: (id) => {
      const idx = rafQueue.findIndex((x) => x.id === id);
      if (idx >= 0) rafQueue.splice(idx, 1);
    },
    addEventListener(type, fn) {
      const list = listeners.get(type) ?? [];
      list.push(fn);
      listeners.set(type, list);
    },
    removeEventListener(type, fn) {
      const list = listeners.get(type);
      if (list) listeners.set(type, list.filter((f) => f !== fn));
    },
    __TAURI__: {
      core: { invoke: (cmd, args) => invokeHandler(cmd, args) },
      event: {
        listen: async (event, cb) => {
          const list = tauriEvents.get(event) ?? [];
          list.push(cb);
          tauriEvents.set(event, list);
          return () => {};
        },
      },
    },
  };

  Object.assign(globalThis, win, { window: win });

  // Track intervals/timeouts created by UI modules so the test process exits immediately.
  const openIntervals = new Set();
  const openTimeouts = new Set();
  const realSetInterval = globalThis.setInterval;
  const realClearInterval = globalThis.clearInterval;
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  globalThis.setInterval = (fn, ms, ...rest) => {
    const id = realSetInterval(fn, ms, ...rest);
    id.unref?.();
    openIntervals.add(id);
    return id;
  };
  globalThis.clearInterval = (id) => {
    openIntervals.delete(id);
    return realClearInterval(id);
  };
  globalThis.setTimeout = (fn, ms, ...rest) => {
    const id = realSetTimeout((...a) => {
      openTimeouts.delete(id);
      fn(...a);
    }, ms, ...rest);
    if (ms > 50) id.unref?.();
    openTimeouts.add(id);
    return id;
  };
  globalThis.clearTimeout = (id) => {
    openTimeouts.delete(id);
    return realClearTimeout(id);
  };

  return {
    doc,
    win,
    FakeEvent,
    flushRaf() {
      const batch = rafQueue.splice(0);
      for (const { fn } of batch) fn(performance.now());
    },
    pendingRafCount() {
      return rafQueue.length;
    },
    setInvoke(fn) {
      invokeHandler = fn ?? defaultInvoke;
    },
    emit(event, payload) {
      for (const cb of tauriEvents.get(event) ?? []) cb({ payload });
    },
    resetBody() {
      for (const id of openIntervals) realClearInterval(id);
      openIntervals.clear();
      for (const id of openTimeouts) realClearTimeout(id);
      openTimeouts.clear();
      rafQueue.length = 0;
      doc.body.replaceChildren();
      doc.activeElement = doc.body;
    },
  };
}

const dom = createDom();
after(() => dom.resetBody());

// Import real app modules once globals are installed.
const { app, complain, tell } = await import("../ui/window/app.js");
const { announce, ask, closeMenu, note, openMenu, pill, progress, settingRow } = await import("../ui/window/controls.js");
const { theWindow } = await import("../ui/window/frame.js");
const { homePage } = await import("../ui/window/home.js");
const { needCard } = await import("../ui/window/needs.js");
const { numbersFoot } = await import("../ui/window/numbers-field.js");
const { yearPage } = await import("../ui/window/year.js");
const { theDictation } = await import("../ui/window/dictation.js");
const { wordPanel } = await import("../ui/window/word-panel.js");
const { footLine } = await import("../ui/window/foot.js");
const { recordingPage } = await import("../ui/window/recording.js");
const { livePage } = await import("../ui/window/live.js");
const { recorder } = await import("../ui/window/recorder.js");
const { dictionaryPage } = await import("../ui/window/dictionary.js");
const { settingsPage } = await import("../ui/window/settings.js");
const { devicesRow } = await import("../ui/window/devices-panel.js");
const { generalRows } = await import("../ui/window/settings-general.js");
const { dictationRows } = await import("../ui/window/settings-dictation.js");
const { privacyRows } = await import("../ui/window/settings-privacy.js");
const { theLesson, voicePage } = await import("../ui/window/voice.js");
const { welcomePage } = await import("../ui/window/welcome.js");
const { guidePage } = await import("../ui/window/guide.js");

function resetApp(overrides = {}) {
  dom.setInvoke(null);
  dom.resetBody();
  closeMenu();
  Object.assign(app, {
    say: words(pageOf("en")),
    hotkey: { id: "rightControl", code: "ControlRight" },
    notices: [],
    model: { ready: true, previousReady: false, problem: false, detail: null, downloadBytes: 646_000_000 },
    download: null,
    voiceLock: { enabled: false, modelReady: true, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 },
    isGettingVoiceLock: false,
    voiceLockProblem: null,
    microphones: { chosen: null, missing: null, inUse: "USB-C Microphone", list: [{ id: "m1", name: "USB-C Microphone" }] },
    microphone: "ready",
    preferences: { coverHistory: false, keepDictations: "forever", solidSurfaces: false, toneProfile: "auto", mediaAutoPause: false, quieterSound: true, windowSize: "normal" },
    platform: { os: "windows", win11: true, transparencyEnabled: true, canPauseMedia: true, canTurnDownSound: true, tray: true },
    startsAtLogin: false,
    version: "0.69.0",
    folder: "C:\\Users\\test\\Ramble",
    history: [{ id: "d1", at: 1798110000, text: "Hello world from test", seconds: 5, hasAudio: true, flags: [{ id: "f1", offset_ms: 2000, label: "Point" }] }],
    recordings: [{ id: "r1", startedAtUnix: 1798110100, duration: 90, title: "Standup", preview: "Good morning", transcriptionState: "complete" }],
    terms: [
      { spoken: "century", written: "Sentry" },
      { spoken: "сентри", written: "Sentry" },
      { spoken: "fig ma", written: "Figma" },
    ],
    devices: { devices: [{ id: "mac", name: "MacBook", met: 1798110000000 }], adding: false, nearby: [], asking: null, problem: null },
    numbers: { words: 120, minutesSaved: 3, wordsPerMinute: 140, daysInARow: 4, today: 20261224, days: [0, 30, 90], year: [{ day: 20261224, words: 120, takes: 2 }] },
    phase: "idle",
    liveWords: "",
    justDeleted: 0,
    problem: null,
    waiting: null,
    isShown: true,
    isFocused: true,
    ...overrides,
  });
  Object.assign(recorder, { phase: "idle", kind: "voice", continuing: null, startedAt: 0, flags: [], hearsComputer: null, microphone: null, left: null });
}

/** Accessible name approximation following accname basics for buttons and controls. */
const accessibleName = (el) => {
  const label = el.getAttribute("aria-label");
  if (label) return label.trim();
  const labelledBy = el.getAttribute("aria-labelledby");
  if (labelledBy) {
    return labelledBy.split(/\s+/).map((id) => dom.doc.getElementById(id)?.textContent ?? "").join(" ").trim();
  }
  const collect = (node) => {
    if (node.nodeType === 3) return node.data;
    if (node.nodeType === 1) {
      if (node.hidden || node.getAttribute("aria-hidden") === "true") return "";
      return node.childNodes.map(collect).join("");
    }
    return "";
  };
  return collect(el).replace(/\s+/g, " ").trim();
};

const hasNestedLive = (root) =>
  root.querySelectorAll('[role="status"], [role="alert"], [aria-live]').some((el) =>
    Boolean(el.parentElement?.closest('[role="status"], [role="alert"], [aria-live]')));

const hasButtonInLive = (root) =>
  root.querySelectorAll('[role="status"] button, [role="alert"] button').length > 0;

// ---------- 1. Shared controls & dialogs ----------

test("ask dialog has modal semantics, h2 title, and aria-describedby warning text", () => {
  resetApp();
  const anchor = dom.doc.body.appendChild(pill({ label: "Delete" }));
  ask(anchor, { title: "Delete all?", text: "Everything is deleted.", yes: "Delete" });
  const dialog = dom.doc.querySelector(".asks");
  assert.equal(dialog.getAttribute("role"), "alertdialog");
  assert.equal(dialog.getAttribute("aria-modal"), "true");
  const h2 = dialog.querySelector("h2");
  assert.ok(h2, "dialog title should be a heading");
  assert.equal(dialog.getAttribute("aria-labelledby"), h2.id);
  const descId = dialog.getAttribute("aria-describedby");
  assert.ok(descId && dom.doc.getElementById(descId)?.textContent.includes("Everything is deleted."));
  closeMenu();
});

test("openMenu hides visual shortcut kbd and tick span from screen readers", () => {
  resetApp();
  const anchor = dom.doc.body.appendChild(pill({ label: "More", "aria-haspopup": "menu", "aria-expanded": "false" }));
  openMenu(anchor, [
    { label: "Удалить", keys: "Del", isChosen: true, act() {} },
  ], { name: "Ещё" });
  const item = dom.doc.querySelector(".menu-item");
  assert.equal(item.querySelector("kbd").getAttribute("aria-hidden"), "true");
  assert.equal(item.querySelector(".menu-tick").getAttribute("aria-hidden"), "true");
  assert.equal(accessibleName(item), "Удалить", "menu item accessible name excludes raw English key legend");
  closeMenu();
});

test("note does not wrap interactive buttons in role=status and progress hides decorative blocks", () => {
  resetApp();
  const close = pill({ icon: "il-close", title: "Close" });
  const notice = note("Damaged file", { control: close });
  dom.doc.body.append(notice);
  assert.equal(hasButtonInLive(dom.doc.body), false, "status region must not wrap interactive buttons");

  const bar = progress("Speech model");
  assert.ok([...bar.children].every((i) => i.getAttribute("aria-hidden") === "true"));
});

test("settingRow links hint to its interactive control via aria-describedby", () => {
  resetApp();
  const btn = pill({ label: "Open folder", does: "folder" });
  const row = settingRow({ id: "folder", title: "Folder", hint: "C:\\Ramble", control: btn });
  dom.doc.body.append(row);
  const descId = btn.getAttribute("aria-describedby");
  assert.ok(descId, "control should reference its hint");
  assert.equal(dom.doc.getElementById(descId)?.textContent, "C:\\Ramble");
});

test("wordPanel uses modal dialog with h2 heading, description, and Tab focus trap", () => {
  resetApp();
  const panel = wordPanel({
    heard: "sentry",
    hear: () => {},
    isOrdinary: async () => false,
    save: async () => {},
    close: () => {},
    step: () => {},
  });
  dom.doc.body.append(panel.node);
  assert.equal(panel.node.getAttribute("aria-modal"), "true");
  const h2 = panel.node.querySelector("h2");
  assert.ok(h2, "wordPanel title should be an h2");
  assert.equal(panel.node.getAttribute("aria-labelledby"), h2.id);
  const descId = panel.node.getAttribute("aria-describedby");
  assert.ok(descId && dom.doc.getElementById(descId)?.textContent.includes("sentry"));

  // Focus trap: Shift+Tab from first enabled control wraps to last enabled control (Cancel, since Save is disabled).
  const first = panel.node.querySelector('[data-does="hear-word"]');
  const cancel = panel.node.querySelector('[data-does="cancel-word"]');
  first.focus();
  const shiftTab = new dom.FakeEvent("keydown", { key: "Tab", shiftKey: true });
  first.dispatchEvent(shiftTab, true);
  assert.equal(shiftTab.defaultPrevented, true);
  assert.equal(dom.doc.activeElement, cancel);

  // Tab from last enabled control wraps back to first.
  const tab = new dom.FakeEvent("keydown", { key: "Tab", shiftKey: false });
  cancel.dispatchEvent(tab, true);
  assert.equal(tab.defaultPrevented, true);
  assert.equal(dom.doc.activeElement, first);
});

// ---------- 2. Window frame, sidebar, and record pill ----------

test("frame spoken region, sidebar expand states, search semantics, decorative dot, covered row, and focus safety", async () => {
  resetApp();
  const { frame } = theWindow({
    home: homePage,
    dictionary: dictionaryPage,
    settings: settingsPage,
    dictation: theDictation,
    recording: recordingPage,
    chosen: () => ({ node: dom.doc.createElement("div") }),
    covered: () => ({ node: dom.doc.createElement("div") }),
    live: livePage,
    voice: voicePage,
    year: yearPage,
    guide: guidePage,
    welcome: welcomePage,
  });
  dom.doc.body.append(frame.host);

  const spoken = dom.doc.getElementById("spoken");
  assert.equal(spoken.getAttribute("role"), "status");
  assert.equal(spoken.getAttribute("aria-atomic"), "true");

  const aside = frame.host.querySelector("aside.side");
  const opener = frame.host.querySelector('[data-does="open-list"]');
  const fold = frame.host.querySelector('[data-does="fold"]');
  assert.ok(aside.id, "sidebar aside has an id for aria-controls");
  assert.equal(opener.getAttribute("aria-controls"), aside.id);
  assert.equal(opener.getAttribute("aria-expanded"), "false");
  assert.equal(fold.getAttribute("aria-controls"), aside.id);
  assert.equal(fold.getAttribute("aria-expanded"), "true");

  const searchInput = frame.host.querySelector("#search");
  const searchLabel = frame.host.querySelector(".search");
  assert.equal(searchInput.getAttribute("role"), "searchbox");
  assert.ok(!searchLabel.title.includes("Ctrl+F"), "search tooltip should not hardcode English Ctrl+F");

  // Covered row exposes accessible text instead of only an aria-hidden bar.
  app.preferences = { ...app.preferences, coverHistory: true };
  recorder.phase = "live";
  recorder.startedAt = 1798110200;
  tell("preferences", "recorder");
  await Promise.resolve();
  dom.flushRaf();
  const liveDot = frame.host.querySelector("#row-live .dot");
  assert.ok(liveDot, "live row exists");
  assert.equal(liveDot.getAttribute("aria-hidden"), "true", "decorative dot in live row must be silent");
  const coveredRow = frame.host.querySelector('.row[data-id="d1"]');
  assert.ok(coveredRow, "dictation row exists");
  assert.ok(accessibleName(coveredRow).includes(english["said.covered"]), "covered row announces covered state");

  // Navigating to welcome (isAlone) while focus is inside the sidebar must not leave focus on document.body.
  recorder.phase = "idle";
  fold.focus();
  assert.equal(dom.doc.activeElement, fold);
  frame.go({ name: "welcome" });
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when sidebar becomes inert");
});

test("record pill disables non-actionable states via aria-disabled, avoids button-in-live, and preserves focus", async () => {
  resetApp();
  const { frame } = theWindow({
    home: homePage, dictionary: dictionaryPage, settings: settingsPage, dictation: theDictation,
    recording: recordingPage, chosen: () => ({ node: dom.doc.createElement("div") }),
    covered: () => ({ node: dom.doc.createElement("div") }), live: livePage, voice: voicePage,
    year: yearPage, guide: guidePage, welcome: welcomePage,
  });
  dom.doc.body.append(frame.host);

  const press = frame.host.querySelector("#record");
  assert.equal(press.getAttribute("aria-disabled"), null);

  // During live/starting/saving, press does nothing and exposes aria-disabled="true".
  recorder.phase = "live";
  tell("recorder");
  await Promise.resolve();
  assert.equal(press.getAttribute("aria-disabled"), "true");

  // Focusing Stop and transitioning to saving removes Stop: focus must move to #record, not document.body.
  const stopBtn = frame.host.querySelector('[data-does="stop"]');
  assert.ok(stopBtn);
  stopBtn.focus();
  assert.equal(dom.doc.activeElement, stopBtn);
  recorder.phase = "saving";
  tell("recorder");
  await Promise.resolve();
  assert.equal(dom.doc.activeElement, press, "focus moves to #record when stop button disappears");

  // Problem & justDeleted notes must not wrap interactive buttons in role=alert/status, and Undo has no English Ctrl+Z title.
  recorder.phase = "idle";
  app.problem = { id: "voice.missing" };
  app.justDeleted = 1;
  tell("recorder", "problem", "justDeleted");
  await Promise.resolve();
  const notesWrap = frame.host.querySelector(".record-notes");
  assert.equal(hasButtonInLive(notesWrap), false, "record notes must not wrap Close/Undo buttons inside live regions");
  const undoBtn = notesWrap.querySelector('[data-does="undo"]');
  assert.ok(undoBtn);
  assert.equal(undoBtn.title, "", "Undo button must not hardcode English Ctrl+Z in title");

  // Closing focused problem note moves focus instead of dropping to document.body.
  const closeProblem = notesWrap.querySelector('[data-does="put-problem-away"]');
  closeProblem.focus();
  closeProblem.click();
  await Promise.resolve();
  assert.notEqual(dom.doc.activeElement, dom.doc.body);
});

// ---------- 3. Pages: Home, Year, Dictation, Recording, Live, Dictionary, Settings, Voice, Welcome, Guide ----------

test("Home need card uses h2, hides foot with inert while taking, and restores focus on dismiss", () => {
  resetApp({ notices: ["notice.historyDamaged"] });
  const fakeFrame = { host: dom.doc.body, go() {}, openSaid() {}, rowOf: () => null };
  const page = homePage(fakeFrame);
  dom.doc.body.append(page.node);

  assert.ok(page.node.querySelector(".home-need h2.need-words"), "need card title should be h2");
  const numbersBtn = page.node.querySelector('[data-does="numbers"]');
  assert.equal(numbersBtn.title, english["stats.picture"]);

  // Dismissing a focused need card restores focus cleanly.
  const dismiss = page.node.querySelector('.home-need [data-does="need"]');
  dismiss.focus();
  dismiss.click();
  page.paint(new Set(["notices"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when need card disappears");

  // While dictating, hidden home-foot is inert.
  numbersBtn.focus();
  app.phase = "listening";
  page.paint(new Set(["phase"]));
  assert.equal(page.node.querySelector(".home-foot").inert, true);
  assert.equal(dom.doc.activeElement.dataset.does, "key");
  page.close();
});

test("Year page does not nest role=status inside .year-news", async () => {
  resetApp();
  dom.setInvoke(async (cmd) => (cmd === "save_picture" ? true : null));
  const page = yearPage({ leave() {} });
  dom.doc.body.append(page.node);
  const save = page.node.querySelector('[data-does="save"]');
  save.click();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(hasNestedLive(page.node), false, "year-news must not nest role=status");
  page.close();
});

test("Dictation page has h1, silent foot-pin icon, and keeps focus on retry", () => {
  resetApp();
  const row = { id: "d2", at: 1798110000, text: "", seconds: 4, hasAudio: true, flags: [{ id: "f1", offset_ms: 1000, label: "Mark" }] };
  app.history = [row];
  const fakeFrame = { host: dom.doc.body, rowOf: () => row, playSaid() {}, deleteSaid() {} };
  const page = theDictation(fakeFrame, { name: "said", ids: ["d2"] });
  dom.doc.body.append(page.node);

  assert.ok(page.node.querySelector("h1.said-when"), "dictation page must have an h1");

  const foot = footLine(fakeFrame, row, { flags: [{ id: "f1", at: 1, label: "Mark" }] });
  foot.setFlags([{ id: "f1", at: 1, label: "Mark" }]);
  assert.equal(foot.node.querySelector(".foot-pin i").getAttribute("aria-hidden"), "true");
  foot.close();

  // Clicking Try again disables it; focus must not vanish to document.body.
  dom.setInvoke(() => new Promise(() => {}));
  const again = page.node.querySelector('[data-does="again"]');
  again.focus();
  again.click();
  page.paint(new Set(["tryingAgain"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when retry button becomes disabled");
  page.close();
});

test("Recording page avoids nested status / buttons-in-status, uses h2 in recording-none, and keeps focus on make-page", async () => {
  resetApp();
  const row = { id: "r1", startedAtUnix: 1798110100, duration: 90, title: "Standup", preview: "", transcriptionState: "failed" };
  app.recordings = [row];
  dom.setInvoke(async (cmd) => {
    if (cmd === "get_meeting_transcript") return { utterances: [], flags: [] };
    if (cmd === "make_recording_page") return new Promise(() => {});
    return null;
  });
  const fakeFrame = { host: dom.doc.body, rowOf: () => row, shape: { showsList: true }, playSaid() {}, deleteSaid() {} };
  const page = recordingPage(fakeFrame, { name: "said", ids: ["r1"] });
  dom.doc.body.append(page.node);
  await new Promise((r) => setTimeout(r, 0));

  assert.ok(page.node.querySelector(".recording-none h2"), "recording-none title should be h2");
  assert.equal(hasNestedLive(page.node), false);
  assert.equal(hasButtonInLive(page.node), false);

  const makePageBtn = page.node.querySelector('[data-does="make-page"]');
  makePageBtn.focus();
  makePageBtn.click();
  page.paint(new Set(["recordingFile"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when make-page becomes disabled");
  page.close();
});

test("Live page has h1, role=list on marks, no nested status, and keeps focus when sun hides", () => {
  resetApp();
  recorder.phase = "live";
  recorder.kind = "both";
  recorder.hearsComputer = false;
  recorder.flags = [1000];
  const fakeFrame = { go() {} };
  const page = livePage(fakeFrame);
  dom.doc.body.append(page.node);

  assert.ok(page.node.querySelector(".live-over h1"), "live page must have an h1");
  assert.equal(page.node.querySelector(".live-marks").getAttribute("role"), "list");
  assert.equal(hasNestedLive(page.node), false);

  const sun = page.node.querySelector('[data-does="sun"]');
  sun.focus();
  recorder.phase = "saving";
  page.paint(new Set(["recorder"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when sun hides");

  // Left-behind screen (head hidden) still exposes an h1 heading.
  recorder.phase = "idle";
  recorder.left = { words: "Unsaved words", note: null };
  page.paint(new Set(["recorder"]));
  assert.ok(page.node.querySelector(".live-left h1"), "left-behind view must have an h1");
  page.close();
});

test("Dictionary multi-variant buttons expose initial aria-expanded and silent arrow", () => {
  resetApp();
  const fakeFrame = { go() {}, openSettings() {} };
  const page = dictionaryPage(fakeFrame, { name: "dictionary" });
  dom.doc.body.append(page.node);

  const fixSentry = page.node.querySelector('[data-does="fix-Sentry"]');
  const removeSentry = page.node.querySelector('[data-does="remove-Sentry"]');
  assert.equal(fixSentry.getAttribute("aria-haspopup"), "menu");
  assert.equal(fixSentry.getAttribute("aria-expanded"), "false");
  assert.equal(removeSentry.getAttribute("aria-haspopup"), "menu");
  assert.equal(removeSentry.getAttribute("aria-expanded"), "false");
  assert.equal(page.node.querySelector(".word-arrow").getAttribute("aria-hidden"), "true");
  page.close();
});

test("Settings disambiguates generic button names, avoids buttons in live notes, and keeps focus on devices & model", () => {
  resetApp({
    notices: ["notice.settingsDamaged"],
    model: { ready: false, previousReady: false, problem: false, detail: null, downloadBytes: 646_000_000 },
    voiceLock: { enabled: false, modelReady: false, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 },
    platform: { os: "linux", win11: false, transparencyEnabled: false, canPauseMedia: false, canTurnDownSound: false, tray: false },
  });
  const fakeFrame = { place: { page: { name: "settings" }, before: { name: "home" } }, pointedSetting: null, go() {} };
  const page = settingsPage(fakeFrame);
  dom.doc.body.append(page.node);

  // Damaged-file notices do not put Close buttons inside role=status.
  assert.equal(hasButtonInLive(page.node), false);

  // Voice and speech model buttons have distinct names including their row title.
  const voiceBtn = page.node.querySelector('[data-does="voice"]');
  const modelBtn = page.node.querySelector('[data-does="speechModel"]');
  const delAllBtn = page.node.querySelector('[data-does="everything"]');
  const quitBtn = page.node.querySelector('[data-does="quit"]');
  assert.ok(accessibleName(voiceBtn).includes(english["settings.voice"]), `got: ${accessibleName(voiceBtn)}`);
  assert.ok(accessibleName(modelBtn).includes(english["voice.title"]), `got: ${accessibleName(modelBtn)}`);
  assert.notEqual(accessibleName(voiceBtn), accessibleName(modelBtn));
  assert.ok(accessibleName(delAllBtn).includes(english["settings.everything"]));
  assert.equal(accessibleName(quitBtn), english["tray.quit"]);

  // Devices row: removing a focused Forget button restores focus inside devices block.
  const forgetBtn = page.node.querySelector('[data-does="forget-mac"]');
  forgetBtn.focus();
  app.devices = { devices: [], adding: false, nearby: [], asking: null, problem: null };
  page.paint(new Set(["devices"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish after forgetting device");

  // Speech model download finishing while Cancel is focused restores focus to the row.
  app.download = { received: 50, total: 100, isStalled: false };
  page.paint(new Set(["model"]));
  const cancelModel = page.node.querySelector('[data-does="speechModel"]');
  assert.ok(accessibleName(cancelModel).includes(english["voice.title"]));
  cancelModel.focus();
  app.download = null;
  app.model = { ...app.model, ready: true };
  page.paint(new Set(["model"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when speechModel Cancel disappears");
  page.close();
});

test("Voice page uses h2 for model notice and keeps focus when button vanishes in same stage", () => {
  resetApp({
    voiceLock: { enabled: false, modelReady: false, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0, requiredSeconds: 12 },
    isGettingVoiceLock: true,
  });
  const page = voicePage({ leave() {} });
  dom.doc.body.append(page.node);

  assert.ok(page.node.querySelector(".lesson-model h2"), "voice model notice title should be h2");
  const cancelBtn = page.node.querySelector('[data-does="cancel-model"]');
  cancelBtn.focus();
  // Stage stays "getting" (because app.download is running), but cancel-model disappears.
  app.isGettingVoiceLock = false;
  app.download = { received: 10, total: 100, isStalled: false };
  page.paint(new Set(["voiceLock", "model"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when cancel-model disappears in same stage");
  page.close();
});

test("Welcome page uses h2 step titles, sets progressbar aria-valuetext, disambiguates buttons, and restores focus", () => {
  resetApp({
    microphone: "missing",
    model: { ready: false, previousReady: false, problem: false, detail: null, downloadBytes: 646_000_000 },
    download: { received: 211_000_000, total: 639_000_000, isStalled: false },
  });
  const page = welcomePage({ go() {}, leave() {} }, { name: "welcome", isReplay: true });
  dom.doc.body.append(page.node);

  assert.equal(page.node.querySelectorAll("h2.step-name").length, 5, "all five setup steps should be h2 headings");
  const bar = page.node.querySelector('[role="progressbar"]');
  assert.ok(bar.getAttribute("aria-valuetext"), "welcome download progressbar must set aria-valuetext");
  const askMic = page.node.querySelector('[data-does="ask-microphone"]');
  assert.ok(accessibleName(askMic).includes(english["settings.microphone"]));
  const cancelDl = page.node.querySelector('[data-does="cancel-download"]');
  assert.ok(accessibleName(cancelDl).includes(english["voice.title"]));

  // Microphone becoming ready replaces ask-microphone with tick: focus must not drop to document.body.
  askMic.focus();
  app.microphone = "ready";
  page.paint(new Set(["microphone"]));
  assert.notEqual(dom.doc.activeElement, dom.doc.body, "focus must not vanish when microphone step completes");
  page.close();
});

test("Guide sets role=list on signs and keeps examples dl persistent across tab switches", () => {
  resetApp();
  const page = guidePage({ leave() {} });
  dom.doc.body.append(page.node);

  assert.equal(page.node.querySelector("ul.signs").getAttribute("role"), "list");
  const dlBefore = page.node.querySelector(".examples dl");
  assert.equal(dlBefore.getAttribute("aria-live"), "polite");
  page.node.querySelector('[data-does="example-said"]').click();
  const dlAfter = page.node.querySelector(".examples dl");
  assert.equal(dlAfter, dlBefore, "examples live region dl must persist instead of being destroyed and recreated");
});

// ---------- 4. Floating dictation line (take.html) ----------

test("take.html uses always-mounted live announcer, toggle state on eye, and focus retention on show-all", async () => {
  const html = read("../ui/take.html");
  // Build the exact #stage and body elements from take.html markup.
  dom.resetBody();
  const stage = dom.doc.createElement("main");
  stage.id = "stage";
  const hebrew = dom.doc.createElement("div"); hebrew.id = "hebrew"; hebrew.hidden = true;
  if (/<div[^>]*id="hebrew"[^>]*role="region"/.test(html)) hebrew.setAttribute("role", "region");
  for (const id of ["undo-hebrew", "keep-hebrew"]) {
    const button = dom.doc.createElement("button"); button.id = id; button.type = "button";
    hebrew.append(button);
  }
  const waitingHebrew = dom.doc.createElement("button"); waitingHebrew.id = "waiting-hebrew"; waitingHebrew.type = "button"; waitingHebrew.hidden = true;
  const caps = dom.doc.createElement("div");
  caps.id = "caps";
  caps.className = "caps";
  caps.hidden = true;
  if (/<div[^>]*id="caps"[^>]*role="status"/.test(html)) caps.setAttribute("role", "status");
  const reeds = dom.doc.createElement("canvas"); reeds.id = "reeds"; reeds.setAttribute("aria-hidden", "true");
  const done = dom.doc.createElement("i"); done.id = "done"; done.hidden = true; done.setAttribute("aria-hidden", "true");
  const need = dom.doc.createElement("i"); need.id = "need"; need.hidden = true; need.setAttribute("aria-hidden", "true");
  const word = dom.doc.createElement("span"); word.id = "word";
  const clockEl = dom.doc.createElement("span"); clockEl.id = "clock"; clockEl.setAttribute("aria-hidden", "true");
  const ends = dom.doc.createElement("kbd"); ends.id = "ends"; ends.hidden = true; ends.setAttribute("aria-hidden", "true");
  caps.append(reeds, done, need, word, clockEl, ends);

  const panel = dom.doc.createElement("div");
  panel.id = "panel";
  panel.className = "panel";
  panel.hidden = true;
  if (/<div[^>]*id="panel"[^>]*role="region"/.test(html)) panel.setAttribute("role", "region");
  const panelLabelMatch = html.match(/<div[^>]*id="panel"[^>]*aria-labelledby="([^"]+)"/);
  if (panelLabelMatch) panel.setAttribute("aria-labelledby", panelLabelMatch[1]);
  const sayP = dom.doc.createElement("p");
  sayP.className = "say";
  if (/<p[^>]*class="say"[^>]*role="status"/.test(html)) sayP.setAttribute("role", "status");
  const reasonNeed = dom.doc.createElement("i"); reasonNeed.id = "reason-need"; reasonNeed.setAttribute("aria-hidden", "true");
  const reasonDone = dom.doc.createElement("i"); reasonDone.id = "reason-done"; reasonDone.hidden = true; reasonDone.setAttribute("aria-hidden", "true");
  const reason = dom.doc.createElement("span"); reason.id = "reason";
  const showWaiting = dom.doc.createElement("button"); showWaiting.id = "show-waiting"; showWaiting.type = "button";
  if (/<button[^>]*id="show-waiting"[^>]*aria-expanded="false"/.test(html)) showWaiting.setAttribute("aria-expanded", "false");
  const controlsMatch = html.match(/<button[^>]*id="show-waiting"[^>]*aria-controls="([^"]+)"/);
  if (controlsMatch) showWaiting.setAttribute("aria-controls", controlsMatch[1]);
  sayP.append(reasonNeed, reasonDone, reason, showWaiting);

  const saidWrap = dom.doc.createElement("div"); saidWrap.id = "said"; saidWrap.hidden = true;
  const wordsBox = dom.doc.createElement("div"); wordsBox.id = "words-box";
  const wordsP = dom.doc.createElement("p"); wordsP.id = "words";
  if (/<p[^>]*id="words"[^>]*tabindex="-1"/.test(html)) wordsP.tabIndex = -1;
  wordsP.scrollHeight = 200;
  wordsP.clientHeight = 60;
  wordsBox.append(wordsP);
  const showAllRow = dom.doc.createElement("div"); showAllRow.id = "show-all-row"; showAllRow.hidden = true;
  const showAll = dom.doc.createElement("button"); showAll.id = "show-all"; showAll.type = "button";
  showAllRow.append(showAll);
  saidWrap.append(wordsBox, showAllRow);

  const noteP = dom.doc.createElement("p"); noteP.id = "note"; noteP.hidden = true;
  const actions = dom.doc.createElement("div"); actions.className = "actions";
  const act = dom.doc.createElement("button"); act.id = "act"; act.type = "button";
  const verb = dom.doc.createElement("span"); verb.id = "verb";
  const key = dom.doc.createElement("kbd"); key.id = "key"; key.setAttribute("aria-hidden", "true");
  act.append(verb, key);
  const later = dom.doc.createElement("button"); later.id = "later"; later.type = "button";
  actions.append(act, waitingHebrew, later);
  panel.append(sayP, saidWrap, noteP, actions);

  stage.append(caps, hebrew, panel);
  dom.doc.body.append(stage);

  // Check static markup requirements on take.html first.
  const spokenMatch = html.match(/<div[^>]*id="spoken"[^>]*>/);
  assert.ok(spokenMatch, "take.html must mount a permanent #spoken live region");
  assert.match(spokenMatch[0], /role="status"/);
  assert.match(spokenMatch[0], /aria-live="polite"/);
  assert.match(spokenMatch[0], /aria-atomic="true"/);
  assert.equal(caps.getAttribute("role"), null, "#caps must not duplicate #spoken as a second live region");
  assert.equal(sayP.getAttribute("role"), null, "p.say must not wrap #show-waiting button in role=status");
  assert.equal(panel.getAttribute("role"), "region");
  assert.equal(panel.getAttribute("aria-labelledby"), "reason");
  assert.equal(showWaiting.getAttribute("aria-expanded"), "false");
  assert.equal(showWaiting.getAttribute("aria-controls"), "said");

  const spoken = dom.doc.createElement("div");
  spoken.id = "spoken";
  spoken.className = "is-only-heard";
  spoken.setAttribute("role", "status");
  spoken.setAttribute("aria-live", "polite");
  spoken.setAttribute("aria-atomic", "true");
  dom.doc.body.append(spoken);

  // Run take.html's module script logic with stubbed reeds and Tauri bridge.
  const scriptMatch = html.match(/<script type="module">([\s\S]*?)<\/script>/);
  assert.ok(scriptMatch);
  const bodyCode = scriptMatch[1]
    .replace(/import\s+\{[^}]*\}\s+from\s+"\.\/l10n\.mjs";/, "")
    .replace(/import\s+\{[^}]*\}\s+from\s+"\.\/field\.js";/, "");
  const listeners = new Map();
  const fakeWindow = {
    __TAURI__: {
      core: {
        invoke: async (cmd) => (cmd === "l10n" ? pageOf("en") : { kind: "hidden" }),
      },
      event: {
        listen: async (name, cb) => { listeners.set(name, cb); },
      },
    },
  };
  const fakeGrow = () => ({ look() {}, phase() {}, clear() {}, level() {} });
  const runTake = new Function("words", "grow", "window", "document", "matchMedia", "getComputedStyle", "addEventListener", "requestAnimationFrame", "cancelAnimationFrame", "setInterval", "clearInterval", "setTimeout", "clearTimeout", "performance", bodyCode);
  runTake(
    words, fakeGrow, fakeWindow, dom.doc, dom.win.matchMedia, dom.win.getComputedStyle,
    () => {}, dom.win.requestAnimationFrame, dom.win.cancelAnimationFrame,
    () => 1, () => {}, (fn) => (fn(), 1), () => {}, performance,
  );
  await new Promise((r) => setTimeout(r, 0));

  const send = (payload) => listeners.get("take-block")({ payload });

  // Tiny recording still announces "Listening" via always-mounted #spoken while #word is hidden.
  send({ kind: "take", mark: "recording", elapsedMs: 0, size: "tiny" });
  dom.flushRaf();
  assert.equal(word.hidden, true);
  assert.equal(caps.getAttribute("aria-label"), english["take.listening"]);
  assert.equal(spoken.textContent, english["take.listening"]);

  // Hands-free, the small size shows nothing but the key that ends it: it is told too.
  send({ kind: "take", mark: "handsFree", elapsedMs: 0, size: "small", key: "rightControl" });
  dom.flushRaf();
  assert.equal(ends.hidden, false);
  assert.equal(ends.textContent, english["key.rightControl"]);
  assert.equal(spoken.textContent, `${english["take.handsFree"]}: ${ends.textContent}`);
  assert.equal(caps.getAttribute("aria-label"), spoken.textContent);

  // The key drawn on the button that inserts is told with it.
  assert.match(html, /<button[^>]*id="act"[^>]*aria-describedby="key"/);

  // Waiting panel announces reason once; toggling eye flips aria-expanded and does not re-announce.
  send({ kind: "waiting", words: "Long text", copied: false, job: "paste", key: "rightControl", keptNowhereElse: false });
  dom.flushRaf();
  assert.equal(spoken.textContent, english["take.notPasted"]);
  assert.equal(showWaiting.getAttribute("aria-expanded"), "false");
  spoken.textContent = "";
  showWaiting.click();
  dom.flushRaf();
  assert.equal(showWaiting.getAttribute("aria-expanded"), "true");
  assert.equal(spoken.textContent, "", "toggling eye must not re-announce the waiting reason");

  // Activating focused #show-all hides it and moves focus to #words instead of dropping to body.
  assert.equal(showAllRow.hidden, false);
  showAll.focus();
  assert.equal(dom.doc.activeElement, showAll);
  showAll.click();
  assert.equal(showAllRow.hidden, true);
  assert.equal(dom.doc.activeElement, wordsP, "focus moves to expanded words when show-all hides itself");

  act.focus();
  send({ kind: "waiting", words: "Long text", copied: true, job: "paste", key: "rightControl", keptNowhereElse: false });
  assert.ok(act.hidden && !later.hidden && dom.doc.activeElement === later);

  // Automatic Hebrew replaces Writing with the correction or retry choice, without dictated words.
  assert.equal(hebrew.getAttribute("role"), "region");
  send({ kind: "take", mark: "working", elapsedMs: 1200, size: "normal" });
  dom.flushRaf();
  assert.equal(spoken.textContent, english["take.writing"]);
  send({ kind: "hebrew", take: 8, retry: false });
  dom.flushRaf();
  assert.equal(hebrew.hidden, false);
  assert.equal(caps.hidden, true);
  assert.equal(dom.doc.getElementById("undo-hebrew").textContent, english["take.notHebrew"]);
  assert.equal(hebrew.getAttribute("aria-label"), english["take.notHebrew"]);
  assert.equal(spoken.textContent, english["take.notHebrew"]);
  send({ kind: "hebrew", take: 8, retry: true });
  dom.flushRaf();
  assert.equal(dom.doc.getElementById("undo-hebrew").textContent, english["voice.retry"]);
  assert.equal(hebrew.getAttribute("aria-label"), english["voice.retry"]);
  assert.equal(spoken.textContent, english["voice.retry"]);

  // Leaving clears #spoken and leaves no pending animation frame.
  send({ kind: "hidden" });
  assert.equal(spoken.textContent, "");
  assert.equal(dom.pendingRafCount(), 0);
});

// ---------- 5. Every page of the window, in every language ----------

const { chosenPage } = await import("../ui/window/chosen.js");
const { coveredPage, unlessCovered } = await import("../ui/window/covered.js");

const known = { enabled: true, modelReady: true, profileReady: true, hasProfile: true, unreadable: false, enrolledSeconds: 12, requiredSeconds: 12 };
const noModel = { ready: false, previousReady: false, problem: false, detail: null, downloadBytes: 646_000_000 };
/** A page, and what is so while it is open. */
const VISITS = [
  { page: { name: "home" }, with: { problem: { id: "voice.missing" }, justDeleted: 1 } },
  { page: { name: "home" }, with: { notices: ["notice.historyDamaged"] } },
  { page: { name: "home" }, with: { model: noModel } },
  { page: { name: "home" }, with: { model: noModel, download: { received: 50, total: 100, isStalled: false } } },
  { page: { name: "home" }, with: { waiting: { kind: "waiting", words: "Unsaved", copied: false, keptNowhereElse: false }, phase: "waiting" } },
  { page: { name: "dictionary" } },
  { page: { name: "settings" } },
  { page: { name: "settings" }, with: { notices: ["notice.settingsDamaged"], model: noModel, download: { received: 50, total: 100, isStalled: false }, voiceLock: known } },
  { page: { name: "settings" }, with: { devices: { devices: [], adding: true, nearby: [{ id: "pc", name: "PC" }], asking: null, problem: null } } },
  { page: { name: "settings" }, with: { devices: { devices: [], adding: true, nearby: [], asking: { id: "pc", name: "PC", digits: "482913", waits: false }, problem: null } } },
  { page: { name: "said", ids: ["d1"] } },
  { page: { name: "said", ids: ["r1"] } },
  { page: { name: "said", ids: ["d1", "r1"] } },
  { page: { name: "said", ids: ["d1"] }, with: { preferences: { ...app.preferences, coverHistory: true } } },
  { page: { name: "live" }, runs: { phase: "live", kind: "both", hearsComputer: false, startedAt: 1798110200, flags: [1000] } },
  { page: { name: "live" }, runs: { phase: "paused", startedAt: 1798110200 } },
  { page: { name: "live" }, runs: { left: { words: "Unsaved words", note: null } } },
  { page: { name: "voice" } },
  { page: { name: "year" } },
  { page: { name: "guide" } },
  { page: { name: "welcome" }, with: { microphone: "missing", model: noModel } },
];
const CONTROLS = new Set(["option", "switch", "menuitem", "menuitemradio", "searchbox"]);
const isSilent = (node) => {
  for (let one = node; one?.nodeType === 1; one = one.parentElement) if (one.hidden || one.inert || one.getAttribute("aria-hidden") === "true") return true;
  return false;
};
const everyNode = (node) => node.children.flatMap((one) => [one, ...everyNode(one)]);
/** These are not called what stands in them: they need a name of their own. */
const NAMED = new Set(["slider", "listbox", "progressbar", "menu", "img", "group", "dialog", "alertdialog", "region", "navigation"]);
const nameOf = (node) => {
  if (NAMED.has(node.getAttribute("role")) || node.localName === "nav") return node.getAttribute("aria-label") || (node.getAttribute("aria-labelledby") && accessibleName(node)) || "";
  return accessibleName(node) || accessibleName(node.closest("label") ?? node) || node.title;
};

/** Goes through `visits` in every one of `languages` in one window, and gives each page, and each menu that opens from it, to `look`. */
async function visitAll({ languages, visits = VISITS }, look) {
  resetApp();
  const { frame } = theWindow({
    home: homePage, dictionary: dictionaryPage, settings: settingsPage, dictation: unlessCovered(theDictation), recording: unlessCovered(recordingPage),
    chosen: chosenPage, covered: coveredPage, live: livePage, voice: voicePage, year: yearPage, guide: guidePage, welcome: welcomePage,
  });
  const settle = async () => {
    for (let turn = 0; turn < 3; turn += 1) await new Promise(setImmediate);
    dom.flushRaf();
  };
  for (const language of languages) {
    const say = words(pageOf(language, JSON.parse(read(`../src-tauri/l10n/${language}.json`))));
    for (const { page, with: more, runs } of visits) {
      resetApp({ ...more, say });
      dom.doc.body.append(frame.host);
      Object.assign(recorder, runs);
      tell("words", "preferences", "recorder", "problem", "justDeleted", "history", "model", "devices", "notices");
      frame.go(page);
      await settle();
      const where = `${page.name} ${page.ids ?? ""} ${language}`;
      look(where);
      for (const opener of everyNode(dom.doc.body).filter((one) => one.getAttribute("aria-haspopup") && !one.disabled && !isSilent(one))) {
        opener.click();
        if (opener.isConnected) assert.equal(opener.getAttribute("aria-expanded"), "true", `${where}: ${nameOf(opener)} is open`);
        look(where, dom.doc.querySelector(".menu"));
        closeMenu();
        if (opener.isConnected) assert.equal(opener.getAttribute("aria-expanded"), "false", `${where}: ${nameOf(opener)} is closed again`);
      }
      frame.go({ name: page.name === "guide" ? "year" : "guide" });
      await settle();
    }
  }
}

test("every control of every page has a role and a name in every language, and points to what is there", async () => {
  const languages = readdirSync(fileURLToPath(new URL("../src-tauri/l10n/", import.meta.url))).map((file) => file.replace(".json", "")).filter((code) => code !== "notes");
  assert.equal(languages.length, 26);
  const wrong = new Set();
  let met = 0;
  await visitAll({ languages }, (where, root = dom.doc.body) => {
    const nodes = everyNode(root);
    const ids = new Set(everyNode(dom.doc.body).map(({ id }) => id));
    for (const node of nodes) {
      for (const link of ["aria-controls", "aria-labelledby", "aria-describedby", "aria-activedescendant"]) {
        for (const id of (node.getAttribute(link) ?? "").split(" ").filter(Boolean)) if (!ids.has(id)) wrong.add(`${where}: ${link} points to ${id}, which is not there`);
      }
      const isControl = ["button", "input", "textarea", "nav"].includes(node.localName) || CONTROLS.has(node.getAttribute("role")) || NAMED.has(node.getAttribute("role")) || node.tabIndex === 0;
      if (!isControl || isSilent(node)) continue;
      met += 1;
      const what = `${where}: ${node.localName} ${node.getAttribute("role") ?? ""} ${node.dataset.does ?? node.id}.${node.className}`;
      const name = nameOf(node);
      if (!name) wrong.add(`${what} has no name`);
      else if (/^[a-z]\w*(\.\w+)+$/i.test(name) || /\{\w+\}/.test(name)) wrong.add(`${what} is called ${name}`);
      if (node.id === "record" && !node.querySelector("kbd").hidden) {
        assert.equal(accessibleName(node), node.querySelector(".record-word").textContent, where);
        assert.equal(toldOf(node), "Ctrl N", where);
      }
      if (node.tabIndex === 0 && !["button", "input", "textarea"].includes(node.localName) && !node.getAttribute("role")) wrong.add(`${what} has no role`);
    }
  });
  assert.ok(met > 10_000, `only ${met} controls met`);
  assert.deepEqual([...wrong], []);
});

// ---------- 6. Shortcuts: what is shown and what is told are the same ----------

const toldOf = (node) => (node.getAttribute("aria-describedby") ?? "").split(" ").filter(Boolean).map((id) => dom.doc.getElementById(id)?.textContent).join(" ");

test("a shortcut that is shown beside a name is told with it, and only while it is shown", async () => {
  const shown = new Set();
  const wrong = new Set();
  await visitAll({ languages: ["en", "ru", "de"] }, (where, root = dom.doc.body) => {
    for (const hint of everyNode(root).filter(({ localName, className }) => localName === "kbd" && className !== "cap")) {
      const owner = hint.closest("button") ?? hint.closest("label").querySelector("input");
      const told = toldOf(owner);
      if (told !== (hint.hidden ? "" : hint.textContent)) wrong.add(`${where}: ${nameOf(owner)} shows ${hint.hidden ? "nothing" : hint.textContent} and tells ${told || "nothing"}`);
      if (!hint.hidden) shown.add(hint.textContent);
    }
  });
  assert.deepEqual([...wrong], []);
  assert.deepEqual([...shown].sort(), ["Ctrl F", "Ctrl N", "Del"]);
});

test("Undo shows its shortcut to whoever looks, and tells it to whoever listens", async () => {
  await visitAll({ languages: ["de"], visits: [VISITS[0]] }, (where, menu) => {
    if (menu) return;
    const undo = dom.doc.querySelector('[data-does="undo"]');
    assert.equal(undo.closest("[title]")?.title, "Ctrl+Z", "under the pointer");
    assert.equal(undo.getAttribute("aria-description"), "Ctrl+Z");
  });
});

// ---------- 7. Which keys count ----------

/** A key as the browser sends it. AltGr on Linux sets neither Ctrl nor Alt. */
const press = (node, key, { altGr = false, ...more } = {}) => {
  const event = new dom.FakeEvent("keydown", { key, code: "", ctrlKey: false, altKey: false, shiftKey: false, metaKey: false, getModifierState: (name) => altGr && name === "AltGraph", ...more });
  node.dispatchEvent(event, true);
  return event;
};
/** Opens `page` in a window of which only the playing is real, and gives what was played to `work`. */
async function onPage(page, id, work) {
  resetApp();
  dom.setInvoke(async (command) => (command === "get_meeting_transcript" ? { utterances: [{ speaker: 0, start: 1, end: 2, text: "One" }, { speaker: 1, start: 3, end: 4, text: "Two" }], flags: [] } : null));
  const played = [];
  const rowOf = () => app.history.concat(app.recordings).find((row) => row.id === id);
  const shown = page({ host: dom.doc.body, shape: { showsList: true }, rowOf, playSaid: (one) => played.push(one), deleteSaid() {} }, { name: "said", ids: [id] });
  dom.doc.body.append(shown.node);
  await new Promise(setImmediate);
  work(shown.node, played);
  shown.close();
}
const altGr = { altGr: true };

test("AltGr with Space, Enter or an arrow is no shortcut on the page of a dictation", async () => {
  await onPage(theDictation, "d1", (page, played) => {
    const text = page.querySelector('[data-does="words"]');
    const foot = page.querySelector(".foot-place");
    for (const node of [text, foot]) for (const key of [" ", "Enter", "ArrowRight"]) assert.equal(press(node, key, altGr).defaultPrevented, false, `AltGr and ${key} on ${node.className}`);
    assert.deepEqual(played, []);
    assert.equal(dom.doc.querySelector(".fix"), null, "no word is opened");

    press(text, " ");
    press(foot, " ");
    assert.deepEqual(played, ["d1", "d1"]);
    for (const node of [text, foot]) assert.equal(press(node, "ArrowRight").defaultPrevented, true, `an arrow on ${node.className}`);
    press(text, "Enter");
    assert.ok(dom.doc.querySelector(".fix"), "Enter opens the word");
  });
});

test("AltGr with Space or an arrow is no shortcut on the page of a recording", async () => {
  await onPage(recordingPage, "r1", (page, played) => {
    const time = page.querySelector(".turn-time");
    assert.equal(press(page, " ", altGr).defaultPrevented, false);
    assert.equal(press(time, "ArrowDown", altGr).defaultPrevented, false);
    assert.deepEqual(played, []);
    press(page, " ");
    assert.deepEqual(played, ["r1"]);
    assert.equal(press(time, "ArrowDown").defaultPrevented, true);
  });
});

test("Ctrl+Home, Ctrl+End and Ctrl+Enter do what they did, and AltGr does not", async () => {
  await visitAll({ languages: ["en"], visits: [VISITS[0]] }, (where, menu) => {
    if (menu) return;
    const list = dom.doc.querySelector("#list");
    const at = () => dom.doc.getElementById(list.getAttribute("aria-activedescendant"))?.getAttribute("aria-posinset");
    press(list, "Home");
    assert.equal(at(), "1");
    press(list, "End", altGr);
    press(list, "End", { ctrlKey: true, altKey: true });
    assert.equal(at(), "1");
    press(list, "End", { ctrlKey: true });
    assert.equal(at(), "2");
    press(list, "Home", { ctrlKey: true });
    assert.equal(at(), "1");
  });

  resetApp();
  const saved = [];
  const panel = wordPanel({ heard: "sentry", isOrdinary: async () => true, save: async (word) => saved.push(word), close() {}, step() {} });
  dom.doc.body.append(panel.node);
  const field = panel.node.querySelector('[data-does="fix"]');
  field.value = "Sentry";
  field.dispatchEvent(new dom.FakeEvent("input"));
  press(field, "Enter", altGr);
  press(field, "Enter", { ctrlKey: true, altKey: true });
  assert.deepEqual(saved, []);
  press(field, "Enter", { ctrlKey: true });
  assert.deepEqual(saved, ["Sentry"]);
  assert.equal(press(field, "Tab", { ctrlKey: true }).defaultPrevented, false, "Ctrl+Tab is not a way round the panel");
});

test("editing and navigating in the same window", async (t) => {
  resetApp();
  dom.doc.body._events.clear(); // earlier windows had document listeners of their own
  const { frame } = theWindow({
    home: homePage, dictionary: dictionaryPage, settings: settingsPage, dictation: unlessCovered(theDictation),
    recording: recordingPage, chosen: chosenPage, covered: coveredPage, live: livePage,
  });
  dom.doc.body.append(frame.host);
  const find = (selector) => dom.doc.querySelector(selector);
  const control = (does) => find(`[data-does="${does}"]`);
  const focused = () => dom.doc.activeElement;
  const settle = async () => {
    await new Promise(setImmediate);
    dom.flushRaf();
  };
  const type = (field, value) => {
    field.focus();
    field.value = value;
    field.dispatchEvent(new dom.FakeEvent("input"), true);
  };
  const calls = [];
  let terms = ["First", "Second", "Third"].map((written) => ({ spoken: written.toLowerCase(), written }));
  dom.setInvoke(async (command, args) => {
    calls.push(command);
    if (command === "voice_of") return { seconds: 5, wind: [] };
    if (command === "get_meeting_transcript") return { utterances: [], flags: [] };
    if (command === "remove_word") terms = terms.filter((term) => term.spoken !== args.spoken);
    if (command === "add_word") terms = [...terms, args];
    if (command === "dictionary") return terms;
    if (command === "undo_delete") return [];
    if (command === "dictation_history") return app.history;
    if (command === "list_meetings") return app.recordings;
  });

  // Enter activates a button unless the keydown was cancelled.
  async function enter(repeat = false) {
    const target = focused();
    if (!press(target, "Enter", { repeat }).defaultPrevented && target.localName === "button") target.click();
    await settle();
  }

  await t.test("AltGr and input method keys leave edits, menus and history alone", async () => {
    frame.go({ name: "dictionary" });
    type(control("said"), "term");
    type(control("written"), "word");
    const composing = { ctrlKey: true, isComposing: true };
    for (const [key, code] of [["к", "KeyR"], ["з", "KeyP"], ["а", "KeyF"]]) {
      assert.ok(press(focused(), key, { ...composing, code }).defaultPrevented);
    }
    assert.equal(focused().id, "search");
    control("written").focus();
    press(focused(), "а", { ...composing, code: "KeyF", keyCode: 229 });
    assert.equal(focused(), control("written"));
    const modifiers = [altGr, { ...altGr, ctrlKey: true, altKey: true }, { isComposing: true }, { keyCode: 229 }];
    press(focused(), "Process", { code: "KeyN", keyCode: 229, ctrlKey: true });
    for (const mod of modifiers) press(focused(), "Enter", mod);
    await settle();
    assert.ok(!calls.includes("library_record") && !calls.includes("add_word"));
    type(control("said"), "");
    type(control("written"), "");
    frame.openSaid("r1");
    await settle();
    control("rename").click();
    type(control("name"), "draft");
    for (const mod of modifiers) press(focused(), "Enter", mod);
    await enter(true);
    assert.ok(focused() === control("name"));
    press(focused(), "Escape");
    frame.rename("r1");
    await settle();
    for (const mod of modifiers) press(focused(), "Escape", mod);
    assert.equal(focused(), find(".row-name"));
    press(focused(), "Escape");
    assert.ok(!calls.includes("rename_meeting"));
    for (const mod of modifiers) press(find("#list"), "Delete", mod);
    assert.ok(!calls.includes("delete_said"));
    control("record-menu").click();
    const first = focused();
    press(first, "ArrowDown", altGr);
    press(focused(), "Escape", { isComposing: true });
    assert.equal(focused(), first);
    press(first, "Escape");
  });

  await t.test("one Enter removes one word and Undo follows focus", async () => {
    app.terms = terms;
    frame.go({ name: "dictionary" });
    await settle();
    control("remove-First").focus();
    await enter();
    assert.equal(focused(), control("remove-Second"));
    await enter(true);
    assert.equal(terms.length, 2);
    dom.emit("just-deleted", 1);
    await settle();
    const undo = find(".record-notes [data-does=undo]");
    undo.focus();
    calls.length = 0;
    press(undo, "ז", { code: "KeyZ", ctrlKey: true });
    await settle();
    assert.deepEqual(calls.filter((one) => ["undo_delete", "add_word"].includes(one)), ["undo_delete"]);
    press(find(".word-back [data-does=undo]"), "Я", { code: "KeyZ", ctrlKey: true });
    await settle();
    assert.equal(terms.length, 3);
    dom.emit("just-deleted", 0);
  });

  await t.test("Ctrl+Z brings a word back from wherever the keyboard is", async () => {
    // A press on a blank part of the page gives the keyboard to the sheet.
    for (const where of ["#sheet", "[data-does=place-dictionary]", "#record", "#list"]) {
      control("remove-First").click();
      await settle();
      assert.equal(terms.length, 2);
      find(where).focus();
      press(focused(), "z", { code: "KeyZ", ctrlKey: true });
      await settle();
      assert.equal(terms.length, 3, where);
    }
  });

  await t.test("the Enter that chose computer sound cannot confirm the warning", async () => {
    frame.go({ name: "home" });
    control("record-menu").click();
    press(focused(), "ArrowDown");
    await enter();
    assert.equal(focused(), control("yes"));
    for (const mod of [altGr, { ...altGr, ctrlKey: true, altKey: true }, { keyCode: 229 }]) {
      assert.ok(press(focused(), "Enter", mod).defaultPrevented);
    }
    await enter(true);
    assert.ok(find(".asks") && !calls.includes("start_meeting"));
    press(focused(), "Escape");
  });

  await t.test("a correction keeps the keyboard through shortcuts and a second dialog", async () => {
    frame.openSaid("d1");
    await settle();
    control("words").focus();
    await enter();
    const field = control("fix");
    type(field, "edited");
    for (const [key, code] of [["а", "KeyF"], ["л", "KeyK"], ["т", "KeyN"]]) {
      assert.ok(press(field, key, { ctrlKey: true, code }).defaultPrevented);
      assert.ok(focused() === field && field.isConnected && field.value === "edited");
    }
    assert.ok(!calls.includes("library_record") && !calls.includes("fix_word"));
    control("record-menu").focus();
    control("record-menu").click();
    control("record-both").click();
    assert.equal(focused(), control("yes"));
    press(focused(), "Escape");
    assert.ok(focused() === field);
    await enter();
    assert.equal(focused(), control("words"));
    await enter(true);
    assert.equal(control("fix"), null);
  });

  await t.test("arrows report the word position without reading private text", async () => {
    frame.go({ name: "home" });
    frame.openSaid("d1");
    await settle();
    const status = find("#spoken");
    control("words").focus();
    for (const position of [1, 2]) {
      press(focused(), "ArrowRight");
      await settle();
      assert.equal(status.textContent, app.say.say("said.position", { at: position, length: 4 }));
    }
    app.preferences.coverHistory = true;
    tell("preferences");
    await settle();
    assert.ok(find(".covered"));
    assert.doesNotMatch(status.textContent, /Hello|world/);
  });

  await t.test("Copy only takes visible, uncovered dictations", async () => {
    frame.go({ name: "home" });
    app.preferences.coverHistory = false;
    tell("preferences");
    await settle();
    const list = find("#list");
    list.focus();
    press(list, "ф", { ctrlKey: true, code: "KeyA" });
    const copy = () => press(list, "с", { ctrlKey: true, code: "KeyC" });
    calls.length = 0;
    copy();
    await settle();
    assert.ok(control("copy") && calls.includes("copy_history_text"));
    control("scope-recordings").click();
    await settle();
    assert.equal(control("copy"), null);
    calls.length = 0;
    copy();
    await settle();
    assert.ok(!calls.includes("copy_history_text"));
    control("scope-all").click();
    app.preferences.coverHistory = true;
    tell("preferences");
    frame.openSaid("d1");
    await settle();
    find(".row[data-id=d1]").dispatchEvent(new dom.FakeEvent("contextmenu", { clientX: 10, clientY: 10 }), true);
    const item = find(".menu-item");
    assert.equal(toldOf(item), "Ctrl C");
    assert.ok(item.disabled);
    item.click();
    closeMenu();
    assert.ok(!calls.includes("copy_history_text"));
    app.preferences.coverHistory = false;
    tell("preferences");
  });

  await t.test("Escape returns to the current button after a settings refresh", async () => {
    frame.openSettings();
    await settle();
    control("microphone").click();
    const list = [...app.microphones.list, { id: "extra", name: "Extra" }];
    dom.emit("microphones-changed", { ...app.microphones, list });
    await settle();
    assert.equal(control("microphone").getAttribute("aria-expanded"), "true");
    assert.ok(find(".menu").textContent.includes("Extra"));
    press(focused(), "Escape");
    assert.ok(focused() === control("microphone"));
    // The arrows go on from where they stood, and not from the first choice.
    control("microphone").click();
    press(focused(), "End");
    assert.equal(focused().textContent, "Extra");
    dom.emit("microphones-changed", { ...app.microphones, list: [{ id: "new", name: "New" }, ...app.microphones.list] });
    await settle();
    assert.equal(focused().textContent, "Extra");
    press(focused(), "Escape");
    control("everything").click();
    app.history = [...app.history, { ...app.history[0], id: "d2" }];
    tell("history");
    await settle();
    press(focused(), "Escape");
    assert.ok(focused() === control("everything"));
    control("keep").click();
    find(".menu").querySelectorAll("button").find((one) => one.textContent === english["privacy.keep.never"]).click();
    assert.ok(find(".asks"));
    assert.equal(control("keep").getAttribute("aria-expanded"), "false");
    press(focused(), "Escape");
  });

  await t.test("the menu of the right mouse button works beside a correction", async () => {
    frame.openSaid("d1");
    await settle();
    control("words").focus();
    await enter();
    type(control("fix"), "edited");
    find(".row[data-id=d1]").dispatchEvent(new dom.FakeEvent("contextmenu", { clientX: 10, clientY: 10 }), true);
    calls.length = 0;
    find("[role=menu] .menu-item").click();
    await settle();
    assert.ok(calls.includes("copy_history_text"));
    assert.ok(focused() === control("fix") && focused().value === "edited");
    press(focused(), "Escape");
  });

  await t.test("a menu can be left when its button has none any more", async () => {
    app.terms = terms = [{ spoken: "one", written: "Twice" }, { spoken: "two", written: "Twice" }];
    frame.go({ name: "dictionary" });
    await settle();
    control("remove-Twice").click();
    // Another device took one of the two away.
    app.terms = terms = terms.slice(1);
    tell("terms");
    await settle();
    assert.ok(find(".menu").contains(focused()));
    press(focused(), "Escape");
    assert.equal(find(".menu"), null);
    assert.equal(focused(), control("remove-Twice"));
  });

  await t.test("Alt and Space on a button are left to the system", async () => {
    control("place-home").focus();
    assert.equal(press(focused(), " ", { code: "Space", altKey: true }).defaultPrevented, false);
    for (const mod of [altGr, { ...altGr, ctrlKey: true, altKey: true }, { repeat: true }]) {
      assert.ok(press(focused(), " ", { code: "Space", ...mod }).defaultPrevented);
    }
  });
  frame.go({ name: "home" });
});

// ---------- 8. Said once, and never the dictated words ----------

/** Everything a screen reader is told through the one place for it, in turn. */
function listening() {
  const spoken = dom.doc.getElementById("spoken") ?? dom.doc.body.appendChild(Object.assign(dom.doc.createElement("div"), { id: "spoken" }));
  const said = [];
  return {
    said,
    hear() {
      const before = spoken.textContent;
      dom.flushRaf();
      if (spoken.textContent && spoken.textContent !== before) said.push(spoken.textContent);
      spoken.textContent = "";
    },
  };
}

test("a problem stays as it was said when something else comes to stand beside it", async () => {
  resetApp({ problem: { id: "voice.missing" } });
  const { frame } = theWindow({ home: homePage });
  dom.doc.body.append(frame.host);
  const notes = dom.doc.querySelector(".record-notes");
  const count = () => notes.querySelectorAll(".record-note").length;
  const alert = notes.querySelector('[role="alert"]');
  assert.equal(alert.textContent, english["voice.missing"]);
  // An alert that is put in anew is said anew.
  for (const deleted of [1, 0]) {
    app.justDeleted = deleted;
    tell("justDeleted");
    await new Promise(setImmediate);
    assert.equal(count(), 1 + deleted);
    assert.ok(notes.querySelector('[role="alert"]') === alert, `the same alert with ${count()} notes`);
  }
  complain(null);
  await new Promise(setImmediate);
  assert.equal(count(), 0);
});

test("retrying the microphone moves focus to Download when the microphone is ready", async () => {
  resetApp({ microphone: "missing", model: noModel });
  const { frame } = theWindow({ home: homePage, welcome: welcomePage });
  dom.doc.body.append(frame.host);
  frame.go({ name: "welcome", isReplay: true });
  const retry = frame.host.querySelector('[data-does="ask-microphone"]');
  retry.focus();
  retry.click();
  await new Promise(setImmediate);
  assert.equal(app.microphone, "ready");
  assert.equal(dom.doc.activeElement.dataset.does, "download");
  frame.leave();
});

test("recording warnings are announced once, and Retry gives focus to the transcript", async () => {
  resetApp();
  let row = { ...app.recordings[0], transcriptionState: "live" };
  let fails = true;
  dom.setInvoke(async (command) => {
    if (command === "voice_of") return { seconds: 5, wind: [] };
    if (command === "get_meeting_transcript") {
      if (fails) throw { id: "voice.missing" };
      return { utterances: [{ start: 1, end: 3, text: "Private" }], flags: [] };
    }
  });
  const { hear, said } = listening();
  const page = recordingPage({ host: dom.doc.body, shape: { showsList: true }, rowOf: () => row }, { ids: ["r1"] });
  dom.doc.body.append(page.node);
  await new Promise(setImmediate);
  hear();
  const retry = page.node.querySelector('[data-does="read-again"]');
  retry.focus();
  fails = false;
  retry.click();
  await new Promise(setImmediate);
  assert.ok(page.node.contains(dom.doc.activeElement));
  for (const duration of [91, 92]) {
    row = { ...row, transcriptionState: "partial", endReason: "diskFull", duration };
    page.paint(new Set(["recordings"]));
    await new Promise(setImmediate);
    hear();
  }
  assert.deepEqual(said, [english["voice.missing"], [english["recording.diskFull"], english["recording.unfinished"]].join(" ")]);
  page.close();
});

test("a recording that stopped early says why once, however often the arrows pass over it", async () => {
  resetApp();
  dom.setInvoke(async (command) => (command === "voice_of" ? { seconds: 5, wind: [] } : command === "get_meeting_transcript" ? { utterances: [], flags: [] } : null));
  const row = { ...app.recordings[0], id: "early", transcriptionState: "partial", endReason: "diskFull" };
  const { hear, said } = listening();
  for (let passes = 0; passes < 3; passes += 1) {
    const page = recordingPage({ host: dom.doc.body, shape: { showsList: true }, rowOf: () => row }, { ids: ["early"] });
    dom.doc.body.append(page.node);
    await new Promise(setImmediate);
    hear();
    assert.match(page.node.querySelector(".recording-news").textContent, /ran out of space/);
    page.close();
    page.node.remove();
  }
  assert.deepEqual(said, [english["recording.diskFull"]]);
});

test("only one live region reports a microphone failure during voice teaching", async () => {
  resetApp();
  recorder.phase = "paused";
  const { frame } = theWindow({ home: homePage, voice: voicePage });
  dom.doc.body.append(frame.host);
  frame.go({ name: "voice" });
  complain({ id: "take.noMicrophone" });
  await new Promise(setImmediate);
  const messages = dom.doc.querySelectorAll("[role=status],[role=alert]").filter((one) => !isSilent(one) && one.textContent.includes(english["take.noMicrophone"]));
  assert.equal(messages.length, 1);
  frame.leave();
});

test("voice download cancellation is silent and a real failure is spoken", async () => {
  resetApp({ voiceLock: { ...known, modelReady: false, hasProfile: false } });
  const { hear, said } = listening();
  const { frame } = theWindow({ home: homePage, voice: voicePage });
  dom.doc.body.append(frame.host);
  frame.go({ name: "voice" });
  for (const problem of [null, { id: "voice.missing" }]) {
    frame.host.querySelector('[data-does="get-model"]').click();
    await new Promise(setImmediate);
    if (!problem) frame.host.querySelector('[data-does="cancel-model"]').click();
    dom.emit("voice-lock-problem", problem);
    dom.emit("voice-lock-changed", app.voiceLock);
    await new Promise(setImmediate);
    hear();
  }
  assert.deepEqual(said, [english["voice.missing"]]);
  frame.leave();
});

test("a search that finds nothing says so once, however often the list is read again", async () => {
  resetApp();
  dom.setInvoke(async (command) => ({ search_everything: { exact: [], related: [] }, voice_of: { seconds: 5, wind: [] } })[command] ?? null);
  const { frame } = theWindow({ home: homePage });
  dom.doc.body.append(frame.host);
  const field = dom.doc.querySelector("#search");
  const { said, hear } = listening();
  const answered = async () => {
    await pause(150); // it waits for the last letter
    hear();
  };
  const type = async (query) => {
    field.value = query;
    field.dispatchEvent(new dom.FakeEvent("input"));
    await answered();
  };
  await type("zzz");
  assert.equal(said.length, 1);
  app.history = [...app.history];
  tell("history");
  await answered();
  assert.equal(said.length, 1, "the same search again");
  await type("zzzz");
  assert.equal(said.length, 2, "another search");
  field.dispatchEvent(new dom.FakeEvent("compositionstart"));
  field.value = "zzzzz";
  field.dispatchEvent(new dom.FakeEvent("input", { isComposing: true }));
  await answered();
  assert.equal(said.length, 2, "the search is still being composed");
  field.dispatchEvent(new dom.FakeEvent("compositionend"));
  await answered();
  assert.equal(said.length, 3, "the committed query");
  // The window is closed in the middle of a word, and nothing tells the field that the word is over.
  field.dispatchEvent(new dom.FakeEvent("compositionstart"));
  tell("hidden");
  await answered();
  await type("zzz");
  assert.equal(said.length, 4, "the search still looks");
});

test("empty-field composition, pending Enter, and deletions while search waits stay clean", async () => {
  resetApp();
  let hold = null;
  let result = { exact: [], related: [] };
  const queries = [];
  dom.setInvoke(async (command, args) => {
    if (command === "search_everything") {
      queries.push(args.query);
      return hold ? await hold : result;
    }
    if (command === "voice_of") return { seconds: 5, wind: [] };
    return null;
  });
  const { frame } = theWindow({ home: homePage, dictation: theDictation, recording: recordingPage });
  dom.doc.body.append(frame.host);
  const field = dom.doc.querySelector("#search");
  const list = dom.doc.querySelector("#list");

  // Starting IME composition on an empty field and hiding without compositionend must not wedge search.
  assert.equal(field.value, "");
  field.dispatchEvent(new dom.FakeEvent("compositionstart"));
  tell("hidden");
  await new Promise(setImmediate);
  field.value = "zzz";
  field.dispatchEvent(new dom.FakeEvent("input"));
  await pause(150);
  assert.deepEqual(queries, ["zzz"]);

  // A pending Enter action from before hide must not open a row on a later search.
  tell("hidden");
  await new Promise(setImmediate);
  let release;
  hold = new Promise((done) => (release = done));
  field.value = "hello";
  field.dispatchEvent(new dom.FakeEvent("input"));
  field.dispatchEvent(new dom.FakeEvent("keydown", { key: "Enter" }));
  tell("hidden");
  await new Promise(setImmediate);
  const hit = { exact: [{ id: "d1", snippet: "Hello world from test", matches: [[0, 5]], startMs: null }], related: [] };
  release(hit);
  hold = null;
  await new Promise(setImmediate);
  result = hit;
  field.value = "hello";
  field.dispatchEvent(new dom.FakeEvent("input"));
  await pause(150);
  assert.equal(frame.place.page.name, "home");

  // Deleting History while a search answer is still pending must not keep rendering deleted rows.
  tell("hidden");
  await new Promise(setImmediate);
  hold = new Promise((done) => (release = done));
  field.value = "hello";
  field.dispatchEvent(new dom.FakeEvent("input"));
  assert.ok(list.querySelector('.row[data-id="d1"]'));
  app.history = [];
  tell("history");
  await new Promise(setImmediate);
  assert.equal(list.querySelector('.row[data-id="d1"]'), null);
  assert.ok(!list.textContent.includes("Hello world from test"));
  assert.deepEqual(frame.order, ["r1"]);
  app.recordings = [];
  tell("recordings");
  await new Promise(setImmediate);
  assert.deepEqual(frame.order, []);
  assert.equal(list.querySelectorAll(".row").length, 0);
  assert.equal(list.querySelectorAll(".heading").length, 0);

  tell("hidden");
  await new Promise(setImmediate);
  release({ exact: [], related: [] });
  hold = null;
  await new Promise(setImmediate);
});

test("the café is announced without the words that were read there", async () => {
  resetApp({ voiceLock: known });
  dom.setInvoke(async (command) => (command === "lesson_in_a_cafe" ? { withVoice: "My private words", without: "Private words of others", seconds: 5 } : null));
  const { said, hear } = listening();
  const { lesson } = await import("../ui/window/lesson.js");
  lesson.wasRead = true;
  const page = theLesson({ leave() {}, isOver: true });
  dom.doc.body.append(page.node);
  await new Promise(setImmediate);
  hear();
  assert.match(page.node.querySelector(".cafe").textContent, /My private words/, "it stands on the page");
  assert.deepEqual(said, [english["cafe.lead"]]);
  page.close();
  lesson.wasRead = false;
});

test("Home's waiting-word Copy button consumes via take_block_copy and stays pending on failure", async () => {
  resetApp({ waiting: { words: "Wait once.", copied: false, job: "paste", keptNowhereElse: true } });
  const calls = [];
  let reply = () => Promise.reject({ id: "error.copy", with: { detail: "busy" } });
  dom.setInvoke(async (command, args) => {
    calls.push([command, args]);
    if (command === "take_block_copy") return reply();
    return null;
  });
  const card = needCard({ go() {} }, { kind: "notPasted" });
  dom.doc.body.append(card.node);
  const button = card.node.querySelector('[data-does="need"]');

  // Clipboard failure keeps the button uncopied and surfaces the problem.
  button.click();
  await new Promise(setImmediate);
  assert.deepEqual(calls, [["take_block_copy", { words: "Wait once." }]]);
  assert.equal(button.textContent, english["take.copy"]);
  assert.equal(app.problem?.id, "error.copy");

  // Already consumed/changed waiting words do not falsely claim Copied.
  reply = async () => false;
  button.click();
  await new Promise(setImmediate);
  assert.equal(button.textContent, english["take.copy"]);

  // Matching copy succeeds without invoking copy_history_text.
  reply = async () => true;
  button.click();
  await new Promise(setImmediate);
  assert.equal(button.textContent, english["history.copied"]);
  assert.ok(calls.every(([command]) => command !== "copy_history_text"));
});

test("confirming Keep dictations Never stops playback and refreshes History", async () => {
  resetApp();
  const { sound } = await import("../ui/window/sound.js");
  Object.assign(sound, { id: "d1", at: 1, level: 0.4, isPlaying: true });
  const calls = [];
  let rows = [...app.history];
  dom.setInvoke(async (command, args) => {
    calls.push([command, args]);
    if (command === "set_keep_dictations") {
      if (args.retention === "never") rows = [];
      return { ...app.preferences, keepDictations: args.retention };
    }
    if (command === "dictation_history") return rows;
    if (command === "numbers") return app.numbers;
    if (command === "model_report") return app.model;
    return null;
  });
  const keepRow = privacyRows.keep();
  const allRow = privacyRows.everything();
  keepRow.paint();
  allRow.paint();
  dom.doc.body.append(keepRow.node, allRow.node);
  keepRow.node.querySelector('[data-does="keep"]').click();
  dom.doc
    .querySelector(".menu")
    .querySelectorAll("button")
    .find((one) => one.textContent === english["privacy.keep.never"])
    .click();
  dom.doc.querySelector('[data-does="yes"]').click();
  await new Promise(setImmediate);
  await new Promise(setImmediate);
  await new Promise(setImmediate);

  assert.ok(calls.some(([command]) => command === "pause_recording"));
  assert.equal(sound.id, null);
  assert.ok(calls.some(([command, args]) => command === "set_keep_dictations" && args.retention === "never"));
  assert.ok(calls.some(([command]) => command === "dictation_history"));
  assert.deepEqual(app.history, []);
  allRow.paint();
  assert.equal(allRow.node.querySelector('[data-does="everything"]'), null);
  closeMenu();
});

// ---------- 9. Language-table hygiene (no hardcoded text outside tables) ----------

test("all UI files use only strings present in en.json and have no hardcoded user-facing words", () => {
  const all = (folder, endings) =>
    readdirSync(fileURLToPath(new URL(folder, import.meta.url)), { recursive: true })
      .map((name) => name.replaceAll("\\", "/"))
      .filter((name) => endings.test(name))
      .sort()
      .map((name) => ({ name, text: read(`${folder}${name}`) }));
  const bare = (code) => code.replace(/<!--[\s\S]*?-->/g, "").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
  const pages = all("../ui/", /\.html$/);
  const scripts = all("../ui/", /\.m?js$/).map(({ name, text }) => ({ name, text: bare(text) }));
  const isIn = (table, id) => id in table || `${id}#other` in table;
  const groups = [...new Set(Object.keys(english).filter((id) => id.includes(".")).map((id) => id.split(".")[0]))];

  // Every referenced string ID exists in en.json (and in ru.json unless marked KEEP).
  const missingEn = [];
  const missingRu = [];
  for (const { name, text } of [...pages, ...scripts]) {
    const check = (pattern) => {
      for (const [, id] of text.matchAll(pattern)) {
        if (!isIn(english, id)) missingEn.push(`${id} (${name})`);
        else if (notes[id] !== "KEEP" && !isIn(russian, id)) missingRu.push(`${id} (${name})`);
      }
    };
    check(/say\.(?:say|label|count)\(\s*"([^"]+)"/g);
    check(/say\.into\([^,]+,\s*"([^"]+)"/g);
    check(new RegExp(`"((?:${groups.join("|")})\\.(?!m?js")[A-Za-z0-9.]+)"`, "g"));
  }
  assert.deepEqual([...new Set(missingEn)], []);
  assert.deepEqual([...new Set(missingRu)], []);

  // Same hardcoded-text rule as l10n.test.mjs.
  const isName = (text) =>
    !/\p{L}{2}/u.test(text) ||
    ["Ramble", "ramble.is", "dictionary.json"].includes(text) ||
    /^\(?(?:(?:Ctrl|Shift|Alt)[+ ])*(?:[A-Z]|F\d+|Arrow(?:Left|Right|Up|Down)|Page(?:Up|Down)|Key[A-Z]|Home|End|Enter|Escape|Tab|Delete|Del|Backspace)\)?$/.test(text.trim());
  const TECHNICAL = ["DOMContentLoaded", "Canvas", "NFD", "Damaged", "Text"];
  // The game has a table of its own.
  const game = JSON.parse(read("../../../core/ramble-game/texts/words.json"));
  const isOfGame = (name) => /^window\/(?:game|postcard)/.test(name);
  const found = [];
  function literals({ name, text }) {
    const scan = (pattern, isFine) => {
      for (const match of text.matchAll(pattern)) {
        const [, quoted, built] = match;
        const said = (quoted ?? built).replace(/\$\{[^}]*\}/g, "").trim();
        if (!isName(said) && !isFine(said, match.index) && !(isOfGame(name) && said in game.en)) found.push(`${said} (${name})`);
      }
    };
    const string = String.raw`(?:"((?:[^"\\\n]|\\.)*)"|\x60((?:[^\x60\\]|\\.)*)\x60)`;
    const isId = (said) => isIn(english, said) || said.includes("say.");
    scan(new RegExp(String.raw`(?:\b(?:label|title|text|lead|hint|yes|placeholder|alt|textContent|ariaLabel)|"aria-(?:label|description|valuetext|roledescription)")\s*[:=]\s*${string}`, "g"), isId);
    scan(new RegExp(String.raw`"aria-(?:label|description|valuetext|roledescription)",\s*${string}`, "g"), isId);
    scan(new RegExp(String.raw`\bmake\("[a-z0-9]+", \{[^{}]*(?:\{[^{}]*\}[^{}]*)*\}, ${string}`, "g"), () => false);
    scan(new RegExp(string, "g"), (said, at) => {
      if (!/^\p{Lu}\p{L}/u.test(said) || TECHNICAL.includes(said)) return true;
      // Only the key comparison or modifier query itself, never text written to the page.
      return name === "window/keys.mjs" && ["Process", "AltGraph", "Dead"].includes(said) &&
        /(?:\bkey === |\.getModifierState\?\.\()$/.test(text.slice(0, at));
    });
  }
  for (const script of scripts) literals(script);
  assert.deepEqual([...new Set(found)], []);
  for (const word of ["Dead", "AltGraph", "Process"]) {
    literals({ name: "window/keys.mjs", text: `document.getElementById("spoken").append("${word}")` });
    assert.deepEqual(found.splice(0), [`${word} (window/keys.mjs)`]);
  }
});
