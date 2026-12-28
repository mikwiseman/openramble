import { facts, versions } from "./feed.js";
import { grow, still } from "./field.js";

const el = (id) => document.getElementById(id);

/** The words of a version. The list keeps them as HTML; only what the notes are made of is taken over. */
function lay(notes) {
  const parts = new DOMParser().parseFromString(notes, "text/html").body.children;
  const copy = (from, name) => Object.assign(document.createElement(name), { textContent: from.textContent });
  for (const part of parts) {
    if (part.tagName === "P") el("notes").append(copy(part, "p"));
    if (part.tagName === "UL") {
      const list = document.createElement("ul");
      list.append(...[...part.children].map((line) => copy(line, "li")));
      el("notes").append(list);
    }
  }
  el("new").hidden = !el("notes").hasChildNodes();
}

async function show() {
  const answer = await fetch("../appcast.xml");
  if (!answer.ok) return;
  const { early, normal } = versions(new DOMParser().parseFromString(await answer.text(), "text/xml"));
  const version = early ?? normal;
  if (!version) return;
  el("get").href = version.address;
  el("get").textContent = `Download ${version.name}${early ? " early" : ""}`;
  el("facts").textContent = facts(version);
  if (early) {
    lay(early.notes);
    const form = new URL(el("form").href);
    form.searchParams.set("version", `${early.name} (${early.build})`);
    el("form").href = form.href;
  } else {
    el("how").hidden = true;
    el("lead").textContent = "New features in Ramble for the Mac come here first. There is no early version right now, so this is the normal one.";
  }
}
show().catch(() => {}); // the link to all versions stands there already

const meadow = grow(el("meadow"), { size: "stage", seed: 73, hears: false });
meadow.phase("listening", false);
let hand = null;
addEventListener("pointermove", (move) => {
  const now = { x: move.clientX, time: move.timeStamp };
  if (hand && now.time > hand.time && !still.matches) {
    meadow.brush(now.x, ((now.x - hand.x) / (now.time - hand.time)) * 1000);
  }
  hand = now;
}, { passive: true });
